;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
prelude: :gerbil/core
;;; Execution liveness, not observation emission, admission or a result cache.
(import (only-in :std/encoding/json read-json write-json make-JSONReadOptions
                 current-json-read-options)
        (only-in :std/os/pid getpid))
(export execution-idle-seconds execution-total-seconds
        current-execution-progress call-with-execution-progress
        current-execution-progress-port current-execution-progress-check
        execution-progress! execution-progress-status execution-progress-idle-milliseconds
        execution-progress-limit
        call-with-execution-watchdog
        progress-record make-test-progress-reader copy-process-output)

(def execution-idle-seconds 60)
(def execution-total-seconds 600)
(defstruct execution-progress (started last idle total counters sequence emitted scope clock) final: #t)
(def current-execution-progress (make-parameter '()))
(def current-execution-progress-port (make-parameter #f))
(def (milliseconds)
  (quotient (* (current-jiffy) 1000) (jiffies-per-second)))

;; Only bounded scalar progress metadata is retained. No source contexts,
;; objects, outputs or validation results become roots here.
(def (call-with-execution-progress idle total (thunk : :procedure) clock: (clock milliseconds))
  (unless (and (or (not idle) (and (real? idle) (> idle 0) (< idle +inf.0)))
               (or (not total) (and (real? total) (> total 0) (< total +inf.0))))
    (error "invalid execution progress budget" idle total))
  (let* ((now (clock))
         (state (make-execution-progress now now idle total (make-hash-table)
                  0 now (string-append (number->string (getpid)) "/"
                            (symbol->string (gensym 'execution))) clock)))
    (parameterize ((current-execution-progress (cons state (current-execution-progress))))
      (thunk state))))
(def (execution-progress-idle-milliseconds state)
  (let (clock (execution-progress-clock state))
    (using (state :- execution-progress)
      (- (clock) state.last))))
(def (execution-progress-limit state (reason : :symbol))
  (let (idle (execution-progress-idle state))
    (using (state :- execution-progress)
      (if (eq? reason 'idle) idle state.total))))
(def (execution-progress-status state) => (Maybe :symbol)
  (let (now ((execution-progress-clock state)))
    (using (state :- execution-progress)
      (cond ((and state.total
                  (>= (- now state.started) state.total)) 'total)
            ((and state.idle
                  (>= (- now state.last) state.idle)) 'idle)
            (else #f)))))
(def current-execution-progress-check (make-parameter #f))
(def (execution-progress! key count) => :boolean
  ;; A Case can have an authoritative stop even when an inner speculative
  ;; operation caught its interrupt. Reject before advancing any progress.
  (let (check! (current-execution-progress-check))
    (when check! (check!)))
  (unless (and (exact-integer? count) (>= count 0))
    (error "execution progress requires a natural count"))
  (def advanced? #f)
  (for-each
    (lambda (state)
      (let* ((counts (execution-progress-counters state))
             (prior (or (hash-get counts key) 0)))
        (using (state :- execution-progress)
          (when (and (not (execution-progress-status state)) (> count prior)
                     (or (hash-key? counts key) (< (hash-length counts) 4096)))
            (hash-put! counts key count)
            (set! state.last (let (clock state.clock) (clock)))
            (set! state.sequence (+ 1 state.sequence))
            (set! advanced? #t)))))
    (current-execution-progress))
  ;; Relay genuine progress to the supervising Ops process, at most once per
  ;; second. Nothing emits merely because a timer fired. Replays are inert.
  (when (and advanced? (pair? (current-execution-progress)))
    (let* ((state (car (reverse (current-execution-progress))))
           (now ((execution-progress-clock state))))
      (using (state :- execution-progress)
        (when (>= (- now state.emitted) 1000)
          (set! state.emitted now)
          (let (line (call-with-output-string
                       (lambda (port)
                         ;; A preceding command may have emitted an unterminated
                         ;; stdout fragment; protocol records need their own line.
                         (newline port)
                         (display "@yuanxu-progress " port)
                         (write-json port (vector state.scope state.sequence))
                         (newline port))))
            (let (port (or (current-execution-progress-port) (current-error-port)))
              (display line port)
              (force-output port)))))))
  (if advanced? #t #f))

;; Ops and the Case memory sampler share this state. Ops needs a sampler only
;; when it owns an external effect; std/run-process still owns spawn/wait.
(def (call-with-execution-watchdog idle total (thunk : :procedure))
  (call-with-execution-progress idle total
    (lambda (state)
      (def owner (current-thread))
      (def done? #f)
      (def sampler
        (make-thread
          (lambda ()
            (let loop ()
              (thread-sleep! 0.01)
              (unless done?
                (let (reason (execution-progress-status state))
                  (if reason
                    (begin
                      (set! done? #t)
                      (thread-interrupt! owner
                        (lambda () (error "Ops execution budget exceeded" reason))))
                    (loop))))))))
      (thread-start! sampler)
      (dynamic-wind void thunk
        ;; An interrupting sampler can be waiting for this thread's handler;
        ;; joining it here would deadlock unwinding. Match the Case watchdog.
        (lambda () (set! done? #t) (thread-terminate! sampler))))))

(def (progress-record (line : :string) (prefix : :string))
  (and (<= (string-length line) 65536) (string-prefix? prefix line)
       (with-catch (lambda (_) #f)
         (lambda ()
           (parameterize ((current-json-read-options
                            (make-JSONReadOptions key-as-symbol: #t
                              object-as-hash: #t array-as-vector: #t)))
             (call-with-input-string
               (substring line (string-length prefix) (string-length line)) read-json))))))
(def (field record name)
  (using (name : :symbol)
    (and (hash-table? record) (hash-get record name))))
(def (make-test-progress-reader . readers)
  (lambda (line)
    (for-each (lambda (reader) (reader line)) readers)
    (let (record (progress-record line "@yuanxu-progress "))
      (when (and (vector? record) (= (vector-length record) 2)
                 (string? (vector-ref record 0)) (<= (string-length (vector-ref record 0)) 128)
                 (exact-integer? (vector-ref record 1)) (>= (vector-ref record 1) 0))
        (execution-progress! (list 'worker (vector-ref record 0)) (vector-ref record 1))))))

;; std/run-process owns spawn, wait and status propagation. The caller sends
;; stdin before this pump closes it. Lines preserve the Ops progress protocol;
;; chunk modes forward available output without waiting for a newline or EOF.
(def (copy-process-output (process : :port) (port : :port) (progress :? :procedure) (forward :? :port) mode: (mode 'lines))
  (unless (memq mode '(lines text bytes))
    (error "invalid process output mode" mode))
  (when (and progress (not (eq? mode 'lines)))
    (error "process progress requires line mode" mode))
  (close-output-port process)
  (case mode
    ((lines)
     (let loop ((line (read-line process #\newline #t)))
       (unless (eof-object? line)
         (when progress (progress line))
         (display line port) (force-output port)
         (when forward (display line forward) (force-output forward))
         (loop (read-line process #\newline #t)))))
    (else
     (let* ((text? (eq? mode 'text))
            (buffer (if text? (make-string 8192) (make-u8vector 8192)))
            (read-chunk (if text? read-substring read-subu8vector))
            (write-chunk (if text? write-substring write-subu8vector)))
       (let loop ()
         ;; min-count 1 returns available data, including unterminated fragments.
         ;; Gerbil ports retain split UTF-8 decoder state in text mode.
         (let (count (read-chunk buffer 0 8192 process 1))
           (unless (zero? count)
             (write-chunk buffer 0 count port) (force-output port)
             (when forward
               (write-chunk buffer 0 count forward) (force-output forward))
             (loop))))))))
