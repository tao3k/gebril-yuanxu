;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Lightweight Source Epoch stat-stamp, racy-clean guard, and persistent disk
;;; cache for BuildSpec and SourceUnit indices. Deliberately imports only
;;; :gerbil/core and :clan/poo/object runtime so warm cache hits incur zero
;;; extra module-load cost.
prelude: :gerbil/core
(import (only-in :clan/poo/object .o)
        (only-in :std/os/pid getpid)
        (only-in :std/misc/ports read-all-as-u8vector))
(export +epoch-schema-version+
        +epoch-racy-window+
        epoch-now-seconds
        epoch-cache-enabled?
        epoch-cache-root
        epoch-env-fingerprint
        fnv1a-64-hex
        capture-raw-file-stamp
        capture-raw-dir-stamp
        capture-raw-absent-stamp
        raw-stamp-path
        raw-stamp-racy?
        raw-stamp-current?
        raw-stamps-all-current?
        read-file-bytes-fast
        verify-file-bytes-exact
        atomic-write-datum!
        epoch-spec-cache-path
        epoch-lookup-build-spec
        epoch-store-build-spec!
        epoch-unit-index-path
        epoch-load-unit-index
        epoch-store-unit-index!
        epoch-load-ssi-macro-cache
        epoch-store-ssi-macro-cache!)

(def +epoch-schema-version+ 'yuanxu-epoch-v2.1)
;; Gambit's file-info-last-modification-time has 1-second Unix epoch granularity.
;; Mirror Git's "racy-git" invariant: trust stat-only equality strictly when
;; both mtime and ctime are at least 2.0 seconds older than current wall time.
(def +epoch-racy-window+ 2.0)

(def (epoch-now-seconds) => :flonum
  (time->seconds (current-time)))

(def (epoch-cache-enabled?) => :boolean
  (let ((flag (getenv "YUANXU_EPOCH_CACHE" "1")))
    (if (or (string=? flag "0")
            (string=? flag "false")
            (string=? flag "off")
            (string=? flag "no"))
      #f #t)))

(def (epoch-cache-root) => :string
  (path-expand "cache/yuanxu-v2" (gerbil-path)))

(def (epoch-env-fingerprint)
  (list +epoch-schema-version+
        (gerbil-path)
        (getenv "GERBIL_LOADPATH" #f)
        (getenv "CFLAGS" #f)
        (getenv "LDFLAGS" #f)
        (cond-expand (darwin 'darwin) (linux 'linux) (else 'other))))

;; Fast 64-bit FNV-1a hash over UTF-8 bytes of a string -> 16-char lowercase hex.
(def (fnv1a-64-hex (text : :string)) => :string
  (let* ((bytes (string->utf8 text))
         (len (u8vector-length bytes))
         (mask #xffffffffffffffff)
         (prime #x100000001b3))
    (let loop ((i 0) (h #xcbf29ce484222325))
      (if (fx>= i len)
        (let ((hex (number->string h 16)))
          (if (fx< (string-length hex) 16)
            (string-append (make-string (fx- 16 (string-length hex)) #\0) hex)
            hex))
        (let* ((b (u8vector-ref bytes i))
               (h1 (bitwise-xor h b))
               (h2 (bitwise-and (* h1 prime) mask)))
          (loop (fx+ i 1) h2))))))

;; Raw compact stat stamps:
;;   #(file   path dev ino size mtime ctime)
;;   #(dir    path dev ino mtime ctime)
;;   #(absent path)
(def (capture-raw-file-stamp (path : :string))
  (with-catch (lambda (_) #f)
    (lambda ()
      (let ((fi (file-info path #f)))
        (and (eq? (file-info-type fi) 'regular)
             (vector 'file path
                     (file-info-device fi)
                     (file-info-inode fi)
                     (file-info-size fi)
                     (time->seconds (file-info-last-modification-time fi))
                     (time->seconds (file-info-last-change-time fi))))))))

(def (capture-raw-dir-stamp (path : :string))
  (with-catch (lambda (_) #f)
    (lambda ()
      (let ((fi (file-info path #f)))
        (and (eq? (file-info-type fi) 'directory)
             (vector 'dir path
                     (file-info-device fi)
                     (file-info-inode fi)
                     (time->seconds (file-info-last-modification-time fi))
                     (time->seconds (file-info-last-change-time fi))))))))

(def (capture-raw-absent-stamp (path : :string))
  (vector 'absent path))

(def (raw-stamp-path stamp)
  (vector-ref stamp 1))

(def (raw-stamp-racy? stamp (now : :flonum)) => :boolean
  (let ((tag (vector-ref stamp 0)))
    (cond
     ((eq? tag 'file)
      (let ((mtime (vector-ref stamp 5))
            (ctime (vector-ref stamp 6)))
        (if (or (< (- now mtime) +epoch-racy-window+)
                (< (- now ctime) +epoch-racy-window+))
          #t #f)))
     ((eq? tag 'dir)
      (let ((mtime (vector-ref stamp 4))
            (ctime (vector-ref stamp 5)))
        (if (or (< (- now mtime) +epoch-racy-window+)
                (< (- now ctime) +epoch-racy-window+))
          #t #f)))
     (else #f))))

(def (raw-stamp-current? stamp (now : :flonum)) => :boolean
  (let ((tag (vector-ref stamp 0))
        (path (vector-ref stamp 1)))
    (cond
     ((eq? tag 'file)
      (if (raw-stamp-racy? stamp now)
        #f
        (with-catch (lambda (_) #f)
          (lambda ()
            (let ((fi (file-info path #f)))
              (if (and (eq? (file-info-type fi) 'regular)
                       (equal? (file-info-device fi) (vector-ref stamp 2))
                       (equal? (file-info-inode fi) (vector-ref stamp 3))
                       (equal? (file-info-size fi) (vector-ref stamp 4))
                       (let ((mt (time->seconds (file-info-last-modification-time fi)))
                             (ct (time->seconds (file-info-last-change-time fi))))
                         (and (= mt (vector-ref stamp 5))
                              (= ct (vector-ref stamp 6))
                              (>= (- now mt) +epoch-racy-window+)
                              (>= (- now ct) +epoch-racy-window+))))
                #t #f))))))
     ((eq? tag 'dir)
      (if (raw-stamp-racy? stamp now)
        #f
        (with-catch (lambda (_) #f)
          (lambda ()
            (let ((fi (file-info path #f)))
              (if (and (eq? (file-info-type fi) 'directory)
                       (equal? (file-info-device fi) (vector-ref stamp 2))
                       (equal? (file-info-inode fi) (vector-ref stamp 3))
                       (let ((mt (time->seconds (file-info-last-modification-time fi)))
                             (ct (time->seconds (file-info-last-change-time fi))))
                         (and (= mt (vector-ref stamp 4))
                              (= ct (vector-ref stamp 5))
                              (>= (- now mt) +epoch-racy-window+)
                              (>= (- now ct) +epoch-racy-window+))))
                #t #f))))))
     ((eq? tag 'absent)
      (with-catch (lambda (_) #t)
        (lambda ()
          (file-info path #f)
          #f)))
     (else #f))))

(def (raw-stamps-all-current? (stamps : :vector) (now : :flonum)) => :boolean
  (let ((n (vector-length stamps)))
    (let loop ((i 0))
      (cond
       ((fx>= i n) #t)
       ((raw-stamp-current? (vector-ref stamps i) now) (loop (fx+ i 1)))
       (else #f)))))

;; Thread-safe pooled byte scratch for zero-decode disk I/O.
(def +epoch-io-mutex+ (make-mutex 'epoch-io-scratch))
(def +epoch-io-scratch+ (make-u8vector 65536))

(def (call-with-io-scratch (min-size : :fixnum) (action : :procedure))
  (let ((buf #f))
    (dynamic-wind
      (lambda ()
        (mutex-lock! +epoch-io-mutex+)
        (let ((cached +epoch-io-scratch+))
          (if cached
            (begin
              (set! +epoch-io-scratch+ #f)
              (mutex-unlock! +epoch-io-mutex+)
              (set! buf (if (fx>= (u8vector-length cached) min-size)
                          cached
                          (make-u8vector (fxmax min-size 65536)))))
            (begin
              (mutex-unlock! +epoch-io-mutex+)
              (set! buf (make-u8vector (fxmax min-size 65536)))))))
      (lambda () (action buf))
      (lambda ()
        (when buf
          (mutex-lock! +epoch-io-mutex+)
          (when (or (not +epoch-io-scratch+)
                    (fx> (u8vector-length buf) (u8vector-length +epoch-io-scratch+)))
            (set! +epoch-io-scratch+ buf))
          (mutex-unlock! +epoch-io-mutex+))))))

(def (u8vector-prefix-equal? (a : :u8vector) (b : :u8vector) (len : :fixnum)) => :boolean
  (let ()
    (declare (not safe) (fixnum))
    (let loop ((i 0))
      (cond ((fx>= i len) #t)
            ((fx= (##u8vector-ref a i) (##u8vector-ref b i)) (loop (fx+ i 1)))
            (else #f)))))

(def (read-file-bytes-fast (path : :string)) => :u8vector
  (call-with-io-scratch 65536
    (lambda (buf)
      (call-with-input-file path
        (lambda (port)
          (let* ((cap (u8vector-length buf))
                 (n (read-subu8vector buf 0 cap port)))
            (if (fx< n cap)
              (subu8vector buf 0 n)
              (u8vector-concatenate
                (list (subu8vector buf 0 n) (read-all-as-u8vector port))))))))))

(def (verify-file-bytes-exact (path : :string) (expected-bytes : :u8vector))
  (let* ((expected-len (u8vector-length expected-bytes))
         (need (fx+ expected-len 1)))
    (call-with-io-scratch need
      (lambda (buf)
        (call-with-input-file path
          (lambda (port)
            (let ((count (read-subu8vector buf 0 need port)))
              (if (and (fx= count expected-len)
                       (u8vector-prefix-equal? buf expected-bytes expected-len))
                #t
                (let ((prefix (subu8vector buf 0 count)))
                  (if (fx< count need)
                    prefix
                    (u8vector-concatenate (list prefix (read-all-as-u8vector port)))))))))))))

;; Atomic write via unique sibling temp file + rename; never breaks read-only sandboxes.
(def (atomic-write-datum! (path : :string) datum)
  (with-catch (lambda (_) #f)
    (lambda ()
      (let* ((dir (path-directory path))
             (tmp (string-append path ".tmp."
                                 (number->string (getpid)) "."
                                 (symbol->string (gensym 'epoch)))))
        (create-directory* dir)
        (call-with-output-file tmp (lambda (port) (write datum port)))
        (rename-file tmp path)
        #t))))

(def (read-datum-safe (path : :string))
  (with-catch (lambda (_) #f)
    (lambda ()
      (and (file-exists? path)
           (call-with-input-file path read)))))

;; Persistent BuildSpec Epoch Cache
(def (epoch-spec-cache-path (init-file : :string) command-datum (retained : :list)) => :string
  (let* ((key-str (object->string (list +epoch-schema-version+ init-file command-datum retained)))
         (hash (fnv1a-64-hex key-str)))
    (path-expand (string-append "specs/" hash ".spec") (epoch-cache-root))))

(def (epoch-lookup-build-spec (init-file : :string) declaration command-datum (retained : :list))
  (and (epoch-cache-enabled?)
       (let* ((cache-path (epoch-spec-cache-path init-file command-datum retained))
              (payload (read-datum-safe cache-path)))
         (and (vector? payload)
              (fx= (vector-length payload) 10)
              (eq? (vector-ref payload 0) +epoch-schema-version+)
              (equal? (vector-ref payload 1) (epoch-env-fingerprint))
              (equal? (vector-ref payload 2) init-file)
              (equal? (vector-ref payload 3) declaration)
              (equal? (vector-ref payload 4) command-datum)
              (equal? (vector-ref payload 5) retained)
              (let ((now (epoch-now-seconds))
                    (stamps (vector-ref payload 6)))
                (and (vector? stamps)
                     (raw-stamps-all-current? stamps now)
                     (.o (spec := (vector-ref payload 7))
                         (identities := (vector-ref payload 8))
                         (foreign? := (vector-ref payload 9))
                         (stamps := stamps))))))))

(def (epoch-store-build-spec! (init-file : :string) declaration command-datum (retained : :list)
                              (stamps : :vector) (spec : :list) (identities : :list) (foreign? : :boolean))
  (when (epoch-cache-enabled?)
    (let* ((cache-path (epoch-spec-cache-path init-file command-datum retained))
           (payload (vector +epoch-schema-version+
                            (epoch-env-fingerprint)
                            init-file
                            declaration
                            command-datum
                            retained
                            stamps
                            spec
                            identities
                            foreign?)))
      (atomic-write-datum! cache-path payload))))

;; Persistent Per-Package SourceUnit Index Cache
;; Stored as #(version pkg-root env-platform entries-list)
;; Each entry is:
;;   #(path dev ino size mtime ctime raw-pre resolved-pre id ns header-free?
;;     deps unknown-heads local-import-macro? dynamic-import? reexports-imports?)
(def (epoch-unit-index-path (pkg-root : :string)) => :string
  (let ((hash (fnv1a-64-hex (string-append (symbol->string +epoch-schema-version+) ":" pkg-root))))
    (path-expand (string-append "units/" hash ".idx") (epoch-cache-root))))

(def (epoch-load-unit-index (pkg-root : :string))
  (let ((tbl (make-hash-table)))
    (when (epoch-cache-enabled?)
      (let ((payload (read-datum-safe (epoch-unit-index-path pkg-root))))
        (when (and (vector? payload)
                   (fx= (vector-length payload) 4)
                   (eq? (vector-ref payload 0) +epoch-schema-version+)
                   (equal? (vector-ref payload 1) pkg-root)
                   (equal? (vector-ref payload 2) (cond-expand (darwin 'darwin) (linux 'linux) (else 'other)))
                   (list? (vector-ref payload 3)))
          (for-each
            (lambda (row)
              (when (and (vector? row) (fx= (vector-length row) 16))
                (hash-put! tbl (vector-ref row 0) row)))
            (vector-ref payload 3)))))
    tbl))

(def (epoch-store-unit-index! (pkg-root : :string) (tbl :~ hash-table?))
  (when (epoch-cache-enabled?)
    (let ((rows '()))
      (hash-for-each (lambda (_k v) (set! rows (cons v rows))) tbl)
      (atomic-write-datum!
        (epoch-unit-index-path pkg-root)
        (vector +epoch-schema-version+
                pkg-root
                (cond-expand (darwin 'darwin) (linux 'linux) (else 'other))
                rows)))))

;; Persistent Foreign `.ssi` Macro-Export Cache
;; Stored as #(version entries-list) where each entry is:
;;   #(mod-sym ssi-path dev ino size mtime ctime macro-sym-list)
(def (epoch-ssi-macro-cache-path) => :string
  (path-expand "units/ssi-macros.idx" (epoch-cache-root)))

(def (epoch-load-ssi-macro-cache)
  (let ((tbl (make-hash-table-eq)))
    (when (epoch-cache-enabled?)
      (let ((payload (read-datum-safe (epoch-ssi-macro-cache-path))))
        (when (and (vector? payload)
                   (fx= (vector-length payload) 2)
                   (eq? (vector-ref payload 0) +epoch-schema-version+)
                   (list? (vector-ref payload 1)))
          (for-each
            (lambda (row)
              (when (and (vector? row) (fx= (vector-length row) 8))
                (hash-put! tbl (vector-ref row 0) row)))
            (vector-ref payload 1)))))
    tbl))

(def (epoch-store-ssi-macro-cache! (tbl :~ hash-table?))
  (when (epoch-cache-enabled?)
    (let ((rows '()))
      (hash-for-each (lambda (_k v) (set! rows (cons v rows))) tbl)
      (atomic-write-datum!
        (epoch-ssi-macro-cache-path)
        (vector +epoch-schema-version+ rows)))))
