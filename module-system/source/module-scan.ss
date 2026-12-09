;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Single-pass SourceUnit lexical scanner for Gerbil module sources.
;;; Authenticates package/header metadata and extracts static import/include/
;;; export/macro-risk descriptors in one compiled pass over the source text,
;;; skipping known safe top-level definition bodies without constructing
;;; `#<AST locat>` syntax trees. Falls back soundly to Gerbil's official
;;; `core-read-module/sexp` on any non-standard reader syntax or header edge case.
prelude: :gerbil/core
(import (only-in :gerbil/expander
                 core-read-module/sexp core-read-module-package
                 core-resolve-library-module-path core-resolve-module-path
                 core-bound-module-prelude? core-library-module-path?
                 current-expander-compiling?
                 module-context? module-context-path
                 prelude-context? prelude-context-path
                 syntax->datum call-with-input-source-file)
        (only-in :gerbil/runtime/gambit current-readtable)
        (only-in :gerbil/runtime/syntax __*readtable*)
        (only-in :std/list/list filter filter-map)
        (only-in :std/misc/ports read-all-as-string))
(export (struct-out module-source-unit)
        scan-module-source-unit
        scan-module-source-header
        +standard-safe-preludes+
        datum-contains-any?
        eval-cond-expand-test
        resolve-rel-ss-path
        resolve-include-path
        collect-import-spec)

(defstruct module-source-unit
  (path
   text
   raw-prelude
   resolved-prelude
   identity
   namespace
   header-free?
   deps
   unknown-heads
   local-import-macro?
   dynamic-import?
   reexports-imports?)
  final: #t)

(def +standard-safe-preludes+
  '(:gerbil/core
    :gerbil/polydactyl
    :tao3k/yuanxu/prelude
    :tao3k/yuanxu/lang
    :tao3k/yuanxu/module-system/source/module-prelude
    :tao3k/yuanxu/module-system/source/config-prelude))

(def +safe-non-import-top-heads+
  '(extern %#extern declare %#declare begin-foreign %#begin-foreign begin-ffi
    def define defvalues define-values defstruct defclass defmethod definterface defgeneric
    defalias define-record-type deftype define-type definline defconst defcall-actor defproto
    .def .defgeneric .defmethod .define-method-combination .defmethod-bundle
    interface implement @implement
    let let* letrec let-values let*-values when unless if cond case set!
    for-each do parameterize with-catch using provide void values error displayln))

(def +macro-def-heads+
  '(defsyntax defrules defrules* defrule defmacro define-syntax define-macro
    defsyntax-call defsyntax/unhygienic))

(def +import-expander-def-heads+
  '(defsyntax-for-import defsyntax-for-import-export))

(def +interesting-top-heads+
  (append '(import %#import include %#include export %#export
            begin %#begin begin-syntax %#begin-syntax
            begin-annotation module %#module cond-expand %#cond-expand)
          +macro-def-heads+
          +import-expander-def-heads+))

(def +import-risk-symbols+
  '(import %#import import-module eval-syntax))

(def (make-head-string-table syms)
  (let ((ht (make-hash-table)))
    (for-each (lambda (s) (hash-put! ht (symbol->string s) s)) syms)
    ht))

(def +safe-head-table+ (make-head-string-table +safe-non-import-top-heads+))
(def +interesting-head-table+ (make-head-string-table +interesting-top-heads+))

(def (datum-contains-any? x syms)
  (cond
   ((symbol? x) (and (memq x syms) #t))
   ((pair? x) (or (datum-contains-any? (car x) syms) (datum-contains-any? (cdr x) syms)))
   ((vector? x)
    (let lp ((i 0) (n (vector-length x)))
      (and (fx< i n) (or (datum-contains-any? (vector-ref x i) syms) (lp (fx+ i 1) n)))))
   (else #f)))

(def (eval-cond-expand-test test features)
  (cond
   ((eq? test 'else) #t)
   ((symbol? test) (and (memq test features) #t))
   ((pair? test)
    (case (car test)
      ((and) (andmap (lambda (t) (eval-cond-expand-test t features)) (cdr test)))
      ((or)  (ormap  (lambda (t) (eval-cond-expand-test t features)) (cdr test)))
      ((not) (and (pair? (cdr test)) (not (eval-cond-expand-test (cadr test) features))))
      (else #f)))
   (else #f)))

(def (resolve-rel-ss-path rel dir)
  (let ((base (if (string-suffix? ".ss" rel) rel (string-append rel ".ss"))))
    (path-normalize (path-expand base dir))))

(def (resolve-include-path rel dir)
  (let ((p (path-normalize (path-expand rel dir))))
    (cond
     ((file-exists? p) p)
     ((file-exists? (string-append p ".ss")) (string-append p ".ss"))
     ((file-exists? (string-append p ".scm")) (string-append p ".scm"))
     (else p))))

(def (read-all-sexps path)
  (parameterize ((current-readtable __*readtable*))
    (call-with-input-source-file path
      (lambda (port)
        (let lp ((acc '()))
          (let ((form (read port)))
            (if (eof-object? form)
              (reverse acc)
              (lp (cons form acc)))))))))

(def (read-single-form-from-substring text start end)
  (parameterize ((current-readtable __*readtable*))
    (call-with-input-string (substring text start end) read)))

(def (join-group-import prefix sub)
  (let ((p (cond ((symbol? prefix) (symbol->string prefix))
                 ((string? prefix) prefix)
                 (else #f)))
        (s (cond ((symbol? sub) (symbol->string sub))
                 ((string? sub) sub)
                 (else #f))))
    (and p s
         (let ((joined (if (and (fx> (string-length p) 0)
                                (char=? (string-ref p (fx- (string-length p) 1)) #\/))
                         (string-append p s)
                         (string-append p "/" s))))
           (if (and (fx> (string-length joined) 0) (char=? (string-ref joined 0) #\:))
             (string->symbol joined)
             joined)))))

;; Extract static import descriptors from one `(import ...)` spec.
;; Each entry is `(vector target kind bindings phi)` where:
;;   target   : colon-symbol `:pkg/mod` or canonical relative `.ss` path string
;;   kind     : 'all | 'only | 'except | 'prefix | 'rename
;;   bindings : filter metadata for foreign macro-export inspection
;;   phi      : integer phase (0 = runtime/phase-0)
(def (collect-import-spec spec dir phi add-dep! mark-dynamic!)
  (def (emit-target! raw kind bindings p)
    (cond
     ((symbol? raw)
      (let ((s (symbol->string raw)))
        (cond
         ((and (fx> (string-length s) 1) (char=? (string-ref s 0) #\:))
          (add-dep! (vector raw kind bindings p)))
         ((or (string-prefix? "./" s) (string-prefix? "../" s))
          (add-dep! (vector (resolve-rel-ss-path s dir) kind bindings p)))
         (else (mark-dynamic!)))))
     ((string? raw)
      (add-dep! (vector (resolve-rel-ss-path raw dir) kind bindings p)))
     (else (mark-dynamic!))))
  (def (walk s kind bindings p)
    (cond
     ((or (symbol? s) (string? s))
      (emit-target! s kind bindings p))
     ((pair? s)
      (case (car s)
        ((for-syntax for-template)
         (for-each (lambda (sub) (walk sub 'all #f (fx+ p 1))) (cdr s)))
        ((runtime:)
         (for-each (lambda (sub) (walk sub 'all #f 0)) (cdr s)))
        ((phi:)
         (if (and (pair? (cdr s)) (integer? (cadr s)))
           (for-each (lambda (sub) (walk sub 'all #f (+ p (cadr s)))) (cddr s))
           (mark-dynamic!)))
        ((only-in)
         (if (pair? (cdr s))
           (if (eq? kind 'all)
             (let ((pairs (filter-map
                            (lambda (item)
                              (cond
                               ((symbol? item) (cons item item))
                               ((and (pair? item) (pair? (cdr item))
                                     (symbol? (car item)) (symbol? (cadr item)))
                                (cons (cadr item) (car item)))
                               (else #f)))
                            (cddr s))))
               (walk (cadr s) 'only pairs p))
             (walk (cadr s) 'all #f p))
           (mark-dynamic!)))
        ((except-in)
         (if (pair? (cdr s))
           (if (eq? kind 'all)
             (walk (cadr s) 'except (filter symbol? (cddr s)) p)
             (walk (cadr s) 'all #f p))
           (mark-dynamic!)))
        ((prefix-in)
         (if (and (pair? (cdr s)) (pair? (cddr s)))
           (let* ((pfx-raw (caddr s))
                  (pfx (cond ((symbol? pfx-raw) (symbol->string pfx-raw))
                             ((string? pfx-raw) pfx-raw)
                             (else #f))))
             (if pfx
               (if (eq? kind 'all)
                 (walk (cadr s) 'prefix pfx p)
                 (walk (cadr s) 'all #f p))
               (mark-dynamic!)))
           (mark-dynamic!)))
        ((rename-in)
         (if (pair? (cdr s))
           (if (eq? kind 'all)
             (let ((pairs (filter-map
                            (lambda (item)
                              (and (pair? item) (pair? (cdr item))
                                   (symbol? (car item)) (symbol? (cadr item))
                                   (cons (cadr item) (car item))))
                            (cddr s))))
               (walk (cadr s) 'rename pairs p))
             (walk (cadr s) 'all #f p))
           (mark-dynamic!)))
        ((in: struct-in)
         (if (pair? (cdr s))
           (walk (cadr s) 'all #f p)
           (mark-dynamic!)))
        ((group-in)
         (if (and (pair? (cdr s)) (pair? (cddr s)))
           (let ((prefix (cadr s)))
             (for-each
               (lambda (sub)
                 (let ((joined (join-group-import prefix sub)))
                   (if joined
                     (walk joined kind bindings p)
                     (mark-dynamic!))))
               (cddr s)))
           (mark-dynamic!)))
        ((eval:)
         (mark-dynamic!))
        (else
         (mark-dynamic!))))
     (else (mark-dynamic!))))
  (walk spec 'all #f phi))

;; ---------------------------------------------------------------------------
;; Compiled lexical top-level scanner (zero `#<AST locat>` allocation on safe
;; forms; returns `#f` to trigger clean fallback to `core-read-module/sexp`).
;; ---------------------------------------------------------------------------

(def (delim-code? c)
  (or (fx<= c 32)
      (fx= c 40) (fx= c 41)   ; ( )
      (fx= c 91) (fx= c 93)   ; [ ]
      (fx= c 123) (fx= c 125) ; { }
      (fx= c 34) (fx= c 59)   ; " ;
      (fx= c 39) (fx= c 96)   ; ' `
      (fx= c 44)))            ; ,

(def (char-name-code? c)
  (or (and (fx>= c 97) (fx<= c 122)) ; a-z
      (and (fx>= c 65) (fx<= c 90))  ; A-Z
      (and (fx>= c 48) (fx<= c 57))  ; 0-9
      (fx= c 45) (fx= c 95)))        ; - _

(def (skip-line-comment text i n)
  (let lp ((j i))
    (if (fx>= j n) n
      (if (fx= (char->integer (string-ref text j)) 10)
        (fx+ j 1)
        (lp (fx+ j 1))))))

(def (skip-block-comment text i n)
  ;; `i` points right after `#|`.
  (let lp ((j i) (depth 1))
    (cond
     ((fx= depth 0) j)
     ((fx>= (fx+ j 1) n) #f)
     (else
      (let ((c0 (char->integer (string-ref text j)))
            (c1 (char->integer (string-ref text (fx+ j 1)))))
        (cond
         ((and (fx= c0 35) (fx= c1 124)) (lp (fx+ j 2) (fx+ depth 1))) ; #|
         ((and (fx= c0 124) (fx= c1 35)) (lp (fx+ j 2) (fx- depth 1))) ; |#
         (else (lp (fx+ j 1) depth))))))))

(def (skip-quoted-literal text i n quote-code)
  ;; `i` points right after opening `"` or `|`.
  (let lp ((j i))
    (cond
     ((fx>= j n) #f)
     (else
      (let ((c (char->integer (string-ref text j))))
        (cond
         ((fx= c 92) ; backslash escape
          (if (fx>= (fx+ j 1) n) #f (lp (fx+ j 2))))
         ((fx= c quote-code) (fx+ j 1))
         (else (lp (fx+ j 1)))))))))

(def (skip-char-literal text i n)
  ;; `i` points right after `#\`.
  (if (fx>= i n) #f
    (let ((j (fx+ i 1)))
      (let lp ((k j))
        (if (and (fx< k n) (char-name-code? (char->integer (string-ref text k))))
          (lp (fx+ k 1))
          k)))))

(def (matching-closer open-code)
  (cond
   ((fx= open-code 40) 41)
   ((fx= open-code 91) 93)
   ((fx= open-code 123) 125)
   (else #f)))

(def (skip-ws-and-comments text i n)
  ;; Skips whitespace, `;...\n`, `#|...|#`, and `#; <datum>`.
  ;; Returns next index, or `#f` on lexical error / fallback trigger.
  (let lp ((j i))
    (if (fx>= j n) n
      (let ((c (char->integer (string-ref text j))))
        (cond
         ((fx<= c 32) (lp (fx+ j 1)))
         ((fx= c 59) (lp (skip-line-comment text (fx+ j 1) n)))
         ((and (fx= c 35) (fx< (fx+ j 1) n))
          (let ((c2 (char->integer (string-ref text (fx+ j 1)))))
            (cond
             ((fx= c2 124) ; #|
              (let ((next (skip-block-comment text (fx+ j 2) n)))
                (and next (lp next))))
             ((fx= c2 59) ; #; datum comment
              (let ((d-start (skip-ws-and-comments text (fx+ j 2) n)))
                (and d-start
                     (fx< d-start n)
                     (let ((d-end (skip-datum text d-start n)))
                       (and d-end (lp d-end))))))
             (else j))))
         (else j))))))

(def (skip-balanced text i n init-closer)
  ;; `i` points right after the opening `(`, `[`, or `{`.
  (let lp ((j i) (stack (list init-closer)))
    (cond
     ((null? stack) j)
     ((fx>= j n) #f)
     (else
      (let ((c (char->integer (string-ref text j))))
        (cond
         ((fx<= c 32) (lp (fx+ j 1) stack))
         ((fx= c 59) (lp (skip-line-comment text (fx+ j 1) n) stack))
         ((fx= c 34) ; "
          (let ((next (skip-quoted-literal text (fx+ j 1) n 34)))
            (and next (lp next stack))))
         ((fx= c 124) ; |
          (let ((next (skip-quoted-literal text (fx+ j 1) n 124)))
            (and next (lp next stack))))
         ((or (fx= c 40) (fx= c 91) (fx= c 123))
          (lp (fx+ j 1) (cons (matching-closer c) stack)))
         ((or (fx= c 41) (fx= c 93) (fx= c 125))
          (if (fx= c (car stack))
            (lp (fx+ j 1) (cdr stack))
            #f))
         ((fx= c 35) ; #
          (if (fx>= (fx+ j 1) n)
            #f
            (let ((c2 (char->integer (string-ref text (fx+ j 1)))))
              (cond
               ((fx= c2 124) ; #|
                (let ((next (skip-block-comment text (fx+ j 2) n)))
                  (and next (lp next stack))))
               ((fx= c2 92) ; #\
                (let ((next (skip-char-literal text (fx+ j 2) n)))
                  (and next (lp next stack))))
               ((or (fx= c2 34) (fx= c2 60) (fx= c2 46))
                ;; #" raw string, #<< heredoc, or #. read-time eval -> fallback
                #f)
               ((fx= c2 33) ; #!
                ;; #!eof inside form -> fallback; other #!key/#!void/#!rest -> skip atom
                (let ((tok-end (let sk ((k (fx+ j 2)))
                                 (if (or (fx>= k n) (delim-code? (char->integer (string-ref text k))))
                                   k (sk (fx+ k 1))))))
                  (if (string=? (substring text (fx+ j 2) tok-end) "eof")
                    #f
                    (lp tok-end stack))))
               ((fx= c2 59) ; #;
                ;; Inside balanced skip, skip the commented datum cleanly.
                (let ((d-start (skip-ws-and-comments text (fx+ j 2) n)))
                  (and d-start
                       (fx< d-start n)
                       (let ((d-end (skip-datum text d-start n)))
                         (and d-end (lp d-end stack))))))
               (else (lp (fx+ j 1) stack))))))
         (else (lp (fx+ j 1) stack))))))))

(def (skip-datum text i n)
  ;; Skips one Scheme datum starting at `i` (assumed non-ws). Returns end index or `#f`.
  (if (fx>= i n) #f
    (let ((c (char->integer (string-ref text i))))
      (cond
       ((or (fx= c 40) (fx= c 91) (fx= c 123))
        (skip-balanced text (fx+ i 1) n (matching-closer c)))
       ((fx= c 34)
        (skip-quoted-literal text (fx+ i 1) n 34))
       ((fx= c 124)
        (skip-quoted-literal text (fx+ i 1) n 124))
       ((or (fx= c 39) (fx= c 96)) ; ' `
        (let ((next (skip-ws-and-comments text (fx+ i 1) n)))
          (and next (fx< next n) (skip-datum text next n))))
       ((fx= c 44) ; , or ,@
        (let* ((j (if (and (fx< (fx+ i 1) n)
                           (fx= (char->integer (string-ref text (fx+ i 1))) 64))
                    (fx+ i 2) (fx+ i 1)))
               (next (skip-ws-and-comments text j n)))
          (and next (fx< next n) (skip-datum text next n))))
       ((fx= c 35) ; #
        (if (fx>= (fx+ i 1) n) #f
          (let ((c2 (char->integer (string-ref text (fx+ i 1)))))
            (cond
             ((fx= c2 92) (skip-char-literal text (fx+ i 2) n))
             ((or (fx= c2 40) (fx= c2 91) (fx= c2 123))
              (skip-balanced text (fx+ i 2) n (matching-closer c2)))
             ((or (fx= c2 39) (fx= c2 96)) ; #' #`
              (let ((next (skip-ws-and-comments text (fx+ i 2) n)))
                (and next (fx< next n) (skip-datum text next n))))
             ((fx= c2 44) ; #, #,@
              (let* ((j (if (and (fx< (fx+ i 2) n)
                                 (fx= (char->integer (string-ref text (fx+ i 2))) 64))
                          (fx+ i 3) (fx+ i 2)))
                     (next (skip-ws-and-comments text j n)))
                (and next (fx< next n) (skip-datum text next n))))
             ((or (fx= c2 34) (fx= c2 60) (fx= c2 46) (and (fx>= c2 48) (fx<= c2 57)))
              ;; #" #<< #. #0= -> fallback
              #f)
             (else
              ;; #t #f #u8(...) #f32(...) #!void #x123 etc.
              (let lp ((k (fx+ i 2)))
                (if (fx>= k n) n
                  (let ((ck (char->integer (string-ref text k))))
                    (cond
                     ((or (fx= ck 40) (fx= ck 91) (fx= ck 123))
                      (skip-balanced text (fx+ k 1) n (matching-closer ck)))
                     ((delim-code? ck) k)
                     (else (lp (fx+ k 1))))))))))))
       ((or (fx= c 41) (fx= c 93) (fx= c 125))
        #f) ; stray closer -> fallback so Gerbil raises exact syntax error
       (else
        ;; Plain atom (symbol / number / keyword)
        (let lp ((k (fx+ i 1)))
          (if (or (fx>= k n) (delim-code? (char->integer (string-ref text k))))
            k (lp (fx+ k 1)))))))))

(def (read-bare-token text i n)
  ;; Reads a bare token starting at `i` if it begins with an ordinary symbol char.
  ;; Returns `(values token-string end-index)` or `(values #f i)`.
  (if (fx>= i n)
    (values #f i)
    (let ((c (char->integer (string-ref text i))))
      (if (or (delim-code? c) (fx= c 35) (fx= c 124))
        (values #f i)
        (let lp ((k (fx+ i 1)))
          (if (or (fx>= k n) (delim-code? (char->integer (string-ref text k))))
            (values (substring text i k) k)
            (lp (fx+ k 1))))))))

;; Parse leading `prelude:`, `namespace:`, `package:` headers from `text`.
;; Returns `(values 'ok raw-pre ns pkg header-free? next-pos)` or `(values 'fallback #f #f #f #t 0)`.
(def (scan-headers-fast text)
  (let* ((n (string-length text))
         ;; Skip optional `#!...` shebang on line 1 (e.g., `#!/usr/bin/env gxi`).
         (start (if (and (fx>= n 2)
                         (fx= (char->integer (string-ref text 0)) 35)
                         (fx= (char->integer (string-ref text 1)) 33))
                  (skip-line-comment text 2 n)
                  0)))
    (let lp ((i start) (pre #f) (ns #f) (pkg #f) (header-free? #t))
      (let ((p (skip-ws-and-comments text i n)))
        (if (not p)
          (values 'fallback #f #f #f #t 0)
          (if (fx>= p n)
            (values 'ok pre ns pkg header-free? p)
            (let-values (((tok tok-end) (read-bare-token text p n)))
              (cond
               ((and tok (string=? tok "prelude:"))
                (let ((v-start (skip-ws-and-comments text tok-end n)))
                  (if (or (not v-start) (fx>= v-start n))
                    (values 'fallback #f #f #f #t 0)
                    (let ((v-end (skip-datum text v-start n)))
                      (if (not v-end)
                        (values 'fallback #f #f #f #t 0)
                        (let ((val (with-catch (lambda (_) #!eof)
                                     (lambda () (read-single-form-from-substring text v-start v-end)))))
                          (if (eof-object? val)
                            (values 'fallback #f #f #f #t 0)
                            (lp v-end val ns pkg #f))))))))
               ((and tok (string=? tok "namespace:"))
                (let ((v-start (skip-ws-and-comments text tok-end n)))
                  (if (or (not v-start) (fx>= v-start n))
                    (values 'fallback #f #f #f #t 0)
                    (let ((v-end (skip-datum text v-start n)))
                      (if (not v-end)
                        (values 'fallback #f #f #f #t 0)
                        (let ((val (with-catch (lambda (_) #!eof)
                                     (lambda () (read-single-form-from-substring text v-start v-end)))))
                          (cond
                           ((symbol? val) (lp v-end pre (symbol->string val) pkg #f))
                           ((string? val) (lp v-end pre val pkg #f))
                           ((eq? val #f)  (lp v-end pre #!void pkg #f))
                           (else (values 'fallback #f #f #f #t 0)))))))))
               ((and tok (string=? tok "package:"))
                (let ((v-start (skip-ws-and-comments text tok-end n)))
                  (if (or (not v-start) (fx>= v-start n))
                    (values 'fallback #f #f #f #t 0)
                    (let ((v-end (skip-datum text v-start n)))
                      (if (not v-end)
                        (values 'fallback #f #f #f #t 0)
                        (let ((val (with-catch (lambda (_) #!eof)
                                     (lambda () (read-single-form-from-substring text v-start v-end)))))
                          (cond
                           ((symbol? val) (lp v-end pre ns (symbol->string val) #f))
                           ((or (string? val) (eq? val #f)) (lp v-end pre ns val #f))
                           (else (values 'fallback #f #f #f #t 0)))))))))
               (else
                (values 'ok pre ns pkg header-free? p))))))))))

(def (normalize-resolved-prelude prelude)
  (cond
   ((module-context? prelude) (module-context-path prelude))
   ((prelude-context? prelude) (prelude-context-path prelude))
   (else prelude)))

(def (resolve-header-identity path pre ns pkg prelude-cache)
  ;; Matches `core-read-module/sexp` lines 1444-1462 identically.
  ;; Returns `(values 'ok raw-pre resolved-pre identity namespace)` or `(values 'fallback ...)`.
  (let-values (((eff-pre eff-ns eff-pkg)
                (if pkg
                  (values pre ns pkg)
                  (core-read-module-package path pre ns))))
    (cond
     ((and eff-pre (or (string? eff-pre) (core-bound-module-prelude? eff-pre)))
      (values 'fallback #f #f #f #f))
     (else
      (let* ((resolved-pre
              (cond
               ((not eff-pre) #f)
               ((core-library-module-path? eff-pre)
                (if (and prelude-cache (hash-key? prelude-cache eff-pre))
                  (hash-ref prelude-cache eff-pre)
                  (let ((r (core-resolve-library-module-path eff-pre)))
                    (when prelude-cache (hash-put! prelude-cache eff-pre r))
                    r)))
               (else eff-pre)))
             (path-id (path-strip-extension (path-strip-directory path)))
             (pkg-id (if eff-pkg (string-append eff-pkg "/" path-id) path-id))
             (module-id (string->symbol pkg-id))
             (module-ns (if (void? eff-ns) #f (or eff-ns pkg-id))))
        (values 'ok eff-pre (normalize-resolved-prelude resolved-pre) module-id module-ns))))))

(def (default-read-source-text path)
  (call-with-input-source-file path read-all-as-string))

;; Fast header-only scan for `read-module-compiler-identity`.
;; Returns `(values resolved-prelude identity namespace header-free? raw-prelude)`.
(def (scan-module-source-header (path : :string)
                                (text #f)
                                read-source: (read-source default-read-source-text)
                                prelude-cache: (prelude-cache #f))
  (let ((src (or text (read-source path))))
    (let-values (((hst raw-pre ns pkg header-free? _pos) (scan-headers-fast src)))
      (if (eq? hst 'ok)
        (let-values (((rst eff-pre res-pre id mns)
                      (resolve-header-identity path raw-pre ns pkg prelude-cache)))
          (if (eq? rst 'ok)
            (values res-pre id mns header-free? eff-pre)
            (let-values (((p id mns _body) (core-read-module/sexp path)))
              (values (normalize-resolved-prelude p) id mns header-free? p))))
        (let-values (((p id mns _body) (core-read-module/sexp path)))
          (values (normalize-resolved-prelude p) id mns
                  (call-with-input-string src
                    (lambda (port)
                      (not (memq (read port) '(prelude: namespace: package:)))))
                  p))))))

;; Walk already-parsed S-exp forms (used for interesting top-level forms and
;; fallback `core-read-module/sexp` bodies).
(def (build-unit-from-forms path text raw-prelude resolved-prelude identity namespace header-free?
                            forms)
  (def deps '())
  (def unknown-heads '())
  (def local-import-macro? #f)
  (def dynamic-import? #f)
  (def reexports-imports? #f)
  (def features (##cond-expand-features))
  (def includes-seen (make-hash-table))
  (def (add-dep! d) (set! deps (cons d deps)))
  (def (mark-dynamic!) (set! dynamic-import? #t))
  (def (note-unknown-head! sym)
    (unless (memq sym unknown-heads)
      (set! unknown-heads (cons sym unknown-heads))))
  (when raw-prelude
    (cond
     ((symbol? raw-prelude)
      (let* ((ps (symbol->string raw-prelude))
             (colon-sym (if (and (fx> (string-length ps) 0) (char=? (string-ref ps 0) #\:))
                          raw-prelude
                          (string->symbol (string-append ":" ps)))))
        (add-dep! (vector colon-sym 'all #f 0))
        (unless (memq colon-sym +standard-safe-preludes+)
          (set! dynamic-import? #t))))
     ((string? raw-prelude)
      (add-dep! (vector (resolve-rel-ss-path raw-prelude (path-directory path)) 'all #f 0))
      (set! dynamic-import? #t))
     (else (set! dynamic-import? #t))))
  (def (walk-forms fs dir)
    (for-each
      (lambda (raw)
        (let ((form (syntax->datum raw)))
          (when (pair? form)
            (let ((head (car form)))
              (cond
               ((or (eq? head 'import) (eq? head '%#import))
                (for-each (lambda (sp) (collect-import-spec sp dir 0 add-dep! mark-dynamic!))
                          (cdr form)))
               ((or (eq? head 'include) (eq? head '%#include))
                (if (and (pair? (cdr form)) (string? (cadr form)))
                  (let ((inc (resolve-include-path (cadr form) dir)))
                    (unless (hash-key? includes-seen inc)
                      (hash-put! includes-seen inc #t)
                      (if (file-exists? inc)
                        (walk-forms (read-all-sexps inc) (path-directory inc))
                        (mark-dynamic!))))
                  (mark-dynamic!)))
               ((or (eq? head 'export) (eq? head '%#export))
                (when (datum-contains-any? (cdr form) '(import:))
                  (set! reexports-imports? #t)))
               ((memq head '(begin %#begin begin-syntax %#begin-syntax))
                (walk-forms (cdr form) dir))
               ((eq? head 'begin-annotation)
                (when (pair? (cdr form))
                  (walk-forms (cddr form) dir)))
               ((memq head '(module %#module))
                (when (pair? (cdr form))
                  (walk-forms (cddr form) dir)))
               ((memq head '(cond-expand %#cond-expand))
                (let lp ((clauses (cdr form)))
                  (when (pair? clauses)
                    (let ((cl (car clauses)))
                      (if (and (pair? cl) (eval-cond-expand-test (car cl) features))
                        (walk-forms (cdr cl) dir)
                        (lp (cdr clauses)))))))
               ((memq head +import-expander-def-heads+)
                (set! local-import-macro? #t))
               ((memq head +macro-def-heads+)
                (when (datum-contains-any? (cdr form) +import-risk-symbols+)
                  (set! local-import-macro? #t)))
               ((memq head +safe-non-import-top-heads+)
                (void))
               ((symbol? head)
                (note-unknown-head! head))
               (else (void)))))))
      fs))
  (walk-forms forms (path-directory path))
  (make-module-source-unit
    path text raw-prelude resolved-prelude identity namespace header-free?
    (reverse deps) unknown-heads local-import-macro? dynamic-import? reexports-imports?))

(def (fallback-scan-module-source-unit path text)
  (let-values (((prelude identity namespace body) (core-read-module/sexp path)))
    (let ((header-free?
           (call-with-input-string text
             (lambda (port)
               (not (memq (read port) '(prelude: namespace: package:))))))
          (res-pre (normalize-resolved-prelude prelude)))
      (build-unit-from-forms
        path text prelude res-pre identity namespace header-free?
        (if (list? body) body '())))))

;; Single-pass compiled top-level scanner producing a `module-source-unit`.
(def (scan-module-source-unit (path : :string)
                              text: (text #f)
                              read-source: (read-source default-read-source-text)
                              prelude-cache: (prelude-cache #f))
  (let ((src (or text (read-source path))))
    (let-values (((hst raw-pre ns pkg header-free? body-start) (scan-headers-fast src)))
      (if (not (eq? hst 'ok))
        (fallback-scan-module-source-unit path src)
        (let-values (((rst eff-pre res-pre id mns)
                      (resolve-header-identity path raw-pre ns pkg prelude-cache)))
          (if (not (eq? rst 'ok))
            (fallback-scan-module-source-unit path src)
            (let ((n (string-length src))
                  (interesting-forms '())
                  (unknown-heads '()))
              (let lp ((i body-start))
                (let ((p (skip-ws-and-comments src i n)))
                  (cond
                   ((not p) (fallback-scan-module-source-unit path src))
                   ((fx>= p n)
                    ;; Fast path succeeded across entire file!
                    ;; Process ONLY the small list of interesting forms (imports/exports/macros).
                    (let ((unit (build-unit-from-forms
                                  path src eff-pre res-pre id mns header-free?
                                  (reverse interesting-forms))))
                      (if (null? unknown-heads)
                        unit
                        (let ((merged (module-source-unit-unknown-heads unit)))
                          (for-each
                            (lambda (sym)
                              (unless (memq sym merged)
                                (set! merged (cons sym merged))))
                            (reverse unknown-heads))
                          (make-module-source-unit
                            path src eff-pre res-pre id mns header-free?
                            (module-source-unit-deps unit)
                            merged
                            (module-source-unit-local-import-macro? unit)
                            (module-source-unit-dynamic-import? unit)
                            (module-source-unit-reexports-imports? unit))))))
                   (else
                    (let ((c (char->integer (string-ref src p))))
                      (cond
                       ((or (fx= c 40) (fx= c 91)) ; ( or [
                        (let ((end (skip-balanced src (fx+ p 1) n (matching-closer c))))
                          (if (not end)
                            (fallback-scan-module-source-unit path src)
                            (let ((hp (skip-ws-and-comments src (fx+ p 1) end)))
                              (if (not hp)
                                (fallback-scan-module-source-unit path src)
                                (let-values (((head-str _hend) (read-bare-token src hp end)))
                                  (cond
                                   ((not head-str)
                                    ;; Non-symbol head or empty list; skip balanced form.
                                    (lp end))
                                   ((hash-key? +safe-head-table+ head-str)
                                    ;; Safe non-import top-level definition: skip body with zero allocation!
                                    (lp end))
                                   ((hash-key? +interesting-head-table+ head-str)
                                    ;; Parse ONLY this single top-level form with plain `read` (no locat).
                                    (let ((form (with-catch (lambda (_) #!eof)
                                                  (lambda () (read-single-form-from-substring src p end)))))
                                      (if (eof-object? form)
                                        (fallback-scan-module-source-unit path src)
                                        (begin
                                          (set! interesting-forms (cons form interesting-forms))
                                          (lp end)))))
                                   (else
                                    (let ((sym (string->symbol head-str)))
                                      (unless (memq sym unknown-heads)
                                        (set! unknown-heads (cons sym unknown-heads))))
                                    (lp end)))))))))
                       ((fx= c 35) ; top-level #... (e.g. #!eof or #lang)
                        (if (and (fx< (fx+ p 1) n)
                                 (fx= (char->integer (string-ref src (fx+ p 1))) 33))
                          (let-values (((tok tok-end) (read-bare-token src (fx+ p 2) n)))
                            (if (and tok (string=? tok "eof"))
                              (lp n)
                              (let ((end (skip-datum src p n)))
                                (if end (lp end) (fallback-scan-module-source-unit path src)))))
                          (fallback-scan-module-source-unit path src)))
                       (else
                        (let ((end (skip-datum src p n)))
                          (if end (lp end) (fallback-scan-module-source-unit path src)))))))))))))))))
