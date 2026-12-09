;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Single-pass SourceUnit lexical scanner + SMP parallel wavefront batch
;;; scanner backed by the V2 Source Epoch persistent unit index.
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
        (only-in :std/misc/ports read-all-as-string)
        :tao3k/yuanxu/module-system/epoch/cache)
(export (struct-out module-source-unit)
        scan-module-source-unit
        scan-module-source-header
        epoch-scan-units-batch!
        unit->index-row
        index-row->unit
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
;; Pure compiled lexical top-level scanner (100% SMP thread-safe).
;; ---------------------------------------------------------------------------

(def (delim-code? c)
  (let ()
    (declare (not safe) (fixnum))
    (or (fx<= c 32)
        (fx= c 40) (fx= c 41)
        (fx= c 91) (fx= c 93)
        (fx= c 123) (fx= c 125)
        (fx= c 34) (fx= c 59)
        (fx= c 39) (fx= c 96)
        (fx= c 44))))

(def (char-name-code? c)
  (let ()
    (declare (not safe) (fixnum))
    (or (and (fx>= c 97) (fx<= c 122))
        (and (fx>= c 65) (fx<= c 90))
        (and (fx>= c 48) (fx<= c 57))
        (fx= c 45) (fx= c 95))))

(def (skip-line-comment text i n)
  (let ()
    (declare (not safe) (fixnum))
    (let lp ((j i))
      (if (fx>= j n) n
        (if (fx= (##char->integer (##string-ref text j)) 10)
          (fx+ j 1)
          (lp (fx+ j 1)))))))

(def (skip-block-comment text i n)
  (let ()
    (declare (not safe) (fixnum))
    (let lp ((j i) (depth 1))
      (cond
       ((fx= depth 0) j)
       ((fx>= (fx+ j 1) n) #f)
       (else
        (let ((c0 (##char->integer (##string-ref text j)))
              (c1 (##char->integer (##string-ref text (fx+ j 1)))))
          (cond
           ((and (fx= c0 35) (fx= c1 124)) (lp (fx+ j 2) (fx+ depth 1)))
           ((and (fx= c0 124) (fx= c1 35)) (lp (fx+ j 2) (fx- depth 1)))
           (else (lp (fx+ j 1) depth)))))))))

(def (skip-quoted-literal text i n quote-code)
  (let ()
    (declare (not safe) (fixnum))
    (let lp ((j i))
      (cond
       ((fx>= j n) #f)
       (else
        (let ((c (##char->integer (##string-ref text j))))
          (cond
           ((fx= c 92)
            (if (fx>= (fx+ j 1) n) #f (lp (fx+ j 2))))
           ((fx= c quote-code) (fx+ j 1))
           (else (lp (fx+ j 1))))))))))

(def (skip-char-literal text i n)
  (let ()
    (declare (not safe) (fixnum))
    (if (fx>= i n) #f
      (let ((j (fx+ i 1)))
        (let lp ((k j))
          (if (and (fx< k n) (char-name-code? (##char->integer (##string-ref text k))))
            (lp (fx+ k 1))
            k))))))

(def (matching-closer open-code)
  (let ()
    (declare (not safe) (fixnum))
    (cond
     ((fx= open-code 40) 41)
     ((fx= open-code 91) 93)
     ((fx= open-code 123) 125)
     (else #f))))

(def (skip-ws-and-comments text i n)
  (let ()
    (declare (not safe) (fixnum))
    (let lp ((j i))
      (if (fx>= j n) n
        (let ((c (##char->integer (##string-ref text j))))
          (cond
           ((fx<= c 32) (lp (fx+ j 1)))
           ((fx= c 59) (lp (skip-line-comment text (fx+ j 1) n)))
           ((and (fx= c 35) (fx< (fx+ j 1) n))
            (let ((c2 (##char->integer (##string-ref text (fx+ j 1)))))
              (cond
               ((fx= c2 124)
                (let ((next (skip-block-comment text (fx+ j 2) n)))
                  (and next (lp next))))
               ((fx= c2 59)
                (let ((d-start (skip-ws-and-comments text (fx+ j 2) n)))
                  (and d-start
                       (fx< d-start n)
                       (let ((d-end (skip-datum text d-start n)))
                         (and d-end (lp d-end))))))
               (else j))))
           (else j)))))))

(def (skip-balanced text i n init-closer)
  (let ()
    (declare (not safe) (fixnum))
    (let lp ((j i) (stack (list init-closer)))
      (cond
       ((null? stack) j)
       ((fx>= j n) #f)
       (else
        (let ((c (##char->integer (##string-ref text j))))
          (cond
           ((fx<= c 32) (lp (fx+ j 1) stack))
           ((fx= c 59) (lp (skip-line-comment text (fx+ j 1) n) stack))
           ((fx= c 34)
            (let ((next (skip-quoted-literal text (fx+ j 1) n 34)))
              (and next (lp next stack))))
           ((fx= c 124)
            (let ((next (skip-quoted-literal text (fx+ j 1) n 124)))
              (and next (lp next stack))))
           ((or (fx= c 40) (fx= c 91) (fx= c 123))
            (lp (fx+ j 1) (cons (matching-closer c) stack)))
           ((or (fx= c 41) (fx= c 93) (fx= c 125))
            (if (fx= c (car stack))
              (lp (fx+ j 1) (cdr stack))
              #f))
           ((fx= c 35)
            (if (fx>= (fx+ j 1) n)
              #f
              (let ((c2 (##char->integer (##string-ref text (fx+ j 1)))))
                (cond
                 ((fx= c2 124)
                  (let ((next (skip-block-comment text (fx+ j 2) n)))
                    (and next (lp next stack))))
                 ((fx= c2 92)
                  (let ((next (skip-char-literal text (fx+ j 2) n)))
                    (and next (lp next stack))))
                 ((or (fx= c2 34) (fx= c2 60) (fx= c2 46))
                  #f)
                 ((fx= c2 33)
                  (let ((tok-end (let sk ((k (fx+ j 2)))
                                   (if (or (fx>= k n) (delim-code? (##char->integer (##string-ref text k))))
                                     k (sk (fx+ k 1))))))
                    (if (string=? (substring text (fx+ j 2) tok-end) "eof")
                      #f
                      (lp tok-end stack))))
                 ((fx= c2 59)
                  (let ((d-start (skip-ws-and-comments text (fx+ j 2) n)))
                    (and d-start
                         (fx< d-start n)
                         (let ((d-end (skip-datum text d-start n)))
                           (and d-end (lp d-end stack))))))
                 (else (lp (fx+ j 1) stack))))))
           (else (lp (fx+ j 1) stack)))))))))

(def (skip-datum text i n)
  (if (fx>= i n) #f
    (let ((c (char->integer (string-ref text i))))
      (cond
       ((or (fx= c 40) (fx= c 91) (fx= c 123))
        (skip-balanced text (fx+ i 1) n (matching-closer c)))
       ((fx= c 34) (skip-quoted-literal text (fx+ i 1) n 34))
       ((fx= c 124) (skip-quoted-literal text (fx+ i 1) n 124))
       ((or (fx= c 39) (fx= c 96))
        (let ((next (skip-ws-and-comments text (fx+ i 1) n)))
          (and next (fx< next n) (skip-datum text next n))))
       ((fx= c 44)
        (let* ((j (if (and (fx< (fx+ i 1) n)
                           (fx= (char->integer (string-ref text (fx+ i 1))) 64))
                    (fx+ i 2) (fx+ i 1)))
               (next (skip-ws-and-comments text j n)))
          (and next (fx< next n) (skip-datum text next n))))
       ((fx= c 35)
        (if (fx>= (fx+ i 1) n) #f
          (let ((c2 (char->integer (string-ref text (fx+ i 1)))))
            (cond
             ((fx= c2 92) (skip-char-literal text (fx+ i 2) n))
             ((or (fx= c2 40) (fx= c2 91) (fx= c2 123))
              (skip-balanced text (fx+ i 2) n (matching-closer c2)))
             ((or (fx= c2 39) (fx= c2 96))
              (let ((next (skip-ws-and-comments text (fx+ i 2) n)))
                (and next (fx< next n) (skip-datum text next n))))
             ((fx= c2 44)
              (let* ((j (if (and (fx< (fx+ i 2) n)
                                 (fx= (char->integer (string-ref text (fx+ i 2))) 64))
                          (fx+ i 3) (fx+ i 2)))
                     (next (skip-ws-and-comments text j n)))
                (and next (fx< next n) (skip-datum text next n))))
             ((or (fx= c2 34) (fx= c2 60) (fx= c2 46) (and (fx>= c2 48) (fx<= c2 57)))
              #f)
             (else
              (let lp ((k (fx+ i 2)))
                (if (fx>= k n) n
                  (let ((ck (char->integer (string-ref text k))))
                    (cond
                     ((or (fx= ck 40) (fx= ck 91) (fx= ck 123))
                      (skip-balanced text (fx+ k 1) n (matching-closer ck)))
                     ((delim-code? ck) k)
                     (else (lp (fx+ k 1))))))))))))
       ((or (fx= c 41) (fx= c 93) (fx= c 125)) #f)
       (else
        (let lp ((k (fx+ i 1)))
          (if (or (fx>= k n) (delim-code? (char->integer (string-ref text k))))
            k (lp (fx+ k 1)))))))))

(def (read-bare-token text i n)
  (if (fx>= i n)
    (values #f i)
    (let ((c (char->integer (string-ref text i))))
      (if (or (delim-code? c) (fx= c 35) (fx= c 124))
        (values #f i)
        (let lp ((k (fx+ i 1)))
          (if (or (fx>= k n) (delim-code? (char->integer (string-ref text k))))
            (values (substring text i k) k)
            (lp (fx+ k 1))))))))

(def (scan-headers-fast text)
  (let* ((n (string-length text))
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

;; Pure SMP-safe lexical scan of source text without touching global expander state.
;; Returns #(ok raw-pre ns pkg header-free? interesting-forms unknown-heads)
;; or #(fallback).
(def (lex-scan-source-text (src : :string))
  (let-values (((hst raw-pre ns pkg header-free? body-start) (scan-headers-fast src)))
    (if (not (eq? hst 'ok))
      (vector 'fallback)
      (let ((n (string-length src))
            (interesting-forms '())
            (unknown-heads '()))
        (let lp ((i body-start))
          (let ((p (skip-ws-and-comments src i n)))
            (cond
             ((not p) (vector 'fallback))
             ((fx>= p n)
              (vector 'ok raw-pre ns pkg header-free?
                      (reverse interesting-forms)
                      (reverse unknown-heads)))
             (else
              (let ((c (char->integer (string-ref src p))))
                (cond
                 ((or (fx= c 40) (fx= c 91))
                  (let ((end (skip-balanced src (fx+ p 1) n (matching-closer c))))
                    (if (not end)
                      (vector 'fallback)
                      (let ((hp (skip-ws-and-comments src (fx+ p 1) end)))
                        (if (not hp)
                          (vector 'fallback)
                          (let-values (((head-str _hend) (read-bare-token src hp end)))
                            (cond
                             ((not head-str) (lp end))
                             ((hash-key? +safe-head-table+ head-str) (lp end))
                             ((hash-key? +interesting-head-table+ head-str)
                              (let ((form (with-catch (lambda (_) #!eof)
                                            (lambda () (read-single-form-from-substring src p end)))))
                                (if (eof-object? form)
                                  (vector 'fallback)
                                  (begin
                                    (set! interesting-forms (cons form interesting-forms))
                                    (lp end)))))
                             (else
                              (let ((sym (string->symbol head-str)))
                                (unless (memq sym unknown-heads)
                                  (set! unknown-heads (cons sym unknown-heads))))
                              (lp end)))))))))
                 ((fx= c 35)
                  (if (and (fx< (fx+ p 1) n)
                           (fx= (char->integer (string-ref src (fx+ p 1))) 33))
                    (let-values (((tok _tok-end) (read-bare-token src (fx+ p 2) n)))
                      (if (and tok (string=? tok "eof"))
                        (lp n)
                        (let ((end (skip-datum src p n)))
                          (if end (lp end) (vector 'fallback)))))
                    (vector 'fallback)))
                 (else
                  (let ((end (skip-datum src p n)))
                    (if end (lp end) (vector 'fallback))))))))))))))

(def (normalize-resolved-prelude prelude)
  (cond
   ((module-context? prelude) (module-context-path prelude))
   ((prelude-context? prelude) (prelude-context-path prelude))
   (else prelude)))

(def (resolve-dir-package path dir-pkg-cache)
  (if (not dir-pkg-cache)
    (core-read-module-package path #f #f)
    (let* ((dir (path-directory path))
           (cached (hash-get dir-pkg-cache dir)))
      (if cached
        (values (vector-ref cached 0) (vector-ref cached 1) (vector-ref cached 2))
        (let-values (((p n k) (core-read-module-package path #f #f)))
          (hash-put! dir-pkg-cache dir (vector p n k))
          (values p n k))))))

(def (resolve-header-identity path pre ns pkg prelude-cache (dir-pkg-cache #f))
  (let-values (((eff-pre eff-ns eff-pkg)
                (cond
                 (pkg (values pre ns pkg))
                 ((void? ns) (core-read-module-package path pre ns))
                 ((and (not pre) (not ns)) (resolve-dir-package path dir-pkg-cache))
                 (else
                  (let-values (((dp dn dk) (resolve-dir-package path dir-pkg-cache)))
                    (values (or pre dp) (or ns dn) dk))))))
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
  (with-catch
    (lambda (_bad-utf8) (call-with-input-source-file path read-all-as-string))
    (lambda () (utf8->string (read-file-bytes-fast path)))))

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

(def (build-unit-from-forms path text raw-prelude resolved-prelude identity namespace header-free?
                            forms (extra-unknown-heads '()))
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
  (for-each note-unknown-head! extra-unknown-heads)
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

(def (materialize-lex-result path src lex prelude-cache (dir-pkg-cache #f))
  (if (not (eq? (vector-ref lex 0) 'ok))
    (fallback-scan-module-source-unit path src)
    (let-values (((rst eff-pre res-pre id mns)
                  (resolve-header-identity path
                                           (vector-ref lex 1)
                                           (vector-ref lex 2)
                                           (vector-ref lex 3)
                                           prelude-cache
                                           dir-pkg-cache)))
      (if (not (eq? rst 'ok))
        (fallback-scan-module-source-unit path src)
        (build-unit-from-forms
          path src eff-pre res-pre id mns
          (vector-ref lex 4)
          (vector-ref lex 5)
          (vector-ref lex 6))))))

(def (scan-module-source-unit (path : :string)
                              text: (text #f)
                              read-source: (read-source default-read-source-text)
                              prelude-cache: (prelude-cache #f))
  (let* ((src (or text (read-source path)))
         (lex (lex-scan-source-text src)))
    (materialize-lex-result path src lex prelude-cache)))

;; Persistent SourceUnit Index serialization helpers
(def (unit->index-row (unit : module-source-unit) (raw-stamp : :vector))
  (and (vector? raw-stamp)
       (eq? (vector-ref raw-stamp 0) 'file)
       (let ((rp (module-source-unit-resolved-prelude unit))
             (rawp (module-source-unit-raw-prelude unit)))
         ;; Only persist pure serializable prelude representations.
         (and (or (not rp) (string? rp) (symbol? rp))
              (or (not rawp) (string? rawp) (symbol? rawp))
              (vector (module-source-unit-path unit)
                      (vector-ref raw-stamp 2) ; dev
                      (vector-ref raw-stamp 3) ; ino
                      (vector-ref raw-stamp 4) ; size
                      (vector-ref raw-stamp 5) ; mtime
                      (vector-ref raw-stamp 6) ; ctime
                      rawp
                      rp
                      (module-source-unit-identity unit)
                      (module-source-unit-namespace unit)
                      (module-source-unit-header-free? unit)
                      (module-source-unit-deps unit)
                      (module-source-unit-unknown-heads unit)
                      (module-source-unit-local-import-macro? unit)
                      (module-source-unit-dynamic-import? unit)
                      (module-source-unit-reexports-imports? unit))))))

(def (index-row->unit (row : :vector))
  (make-module-source-unit
    (vector-ref row 0)
    #f ; text loaded lazily only if needed
    (vector-ref row 6)
    (vector-ref row 7)
    (vector-ref row 8)
    (vector-ref row 9)
    (vector-ref row 10)
    (vector-ref row 11)
    (vector-ref row 12)
    (vector-ref row 13)
    (vector-ref row 14)
    (vector-ref row 15)))

(def (index-row-matches-stamp? (row : :vector) (raw-stamp : :vector) (now : :flonum)) => :boolean
  (if (and (vector? raw-stamp)
           (eq? (vector-ref raw-stamp 0) 'file)
           (equal? (vector-ref row 1) (vector-ref raw-stamp 2))
           (equal? (vector-ref row 2) (vector-ref raw-stamp 3))
           (equal? (vector-ref row 3) (vector-ref raw-stamp 4))
           (= (vector-ref row 4) (vector-ref raw-stamp 5))
           (= (vector-ref row 5) (vector-ref raw-stamp 6))
           (>= (- now (vector-ref raw-stamp 5)) +epoch-racy-window+)
           (>= (- now (vector-ref raw-stamp 6)) +epoch-racy-window+))
    #t #f))

;; SMP-parallel wavefront scanner for a batch of module paths.
;; Uses `unit-index` (per-package persisted hash-table) to skip reading/lexing
;; unchanged files, and parallelizes uncached lexical scans across Gambit SMP
;; threads when multiple cores are active.
;; Returns `(values scanned-alist dirty?)` where each entry is `(cons path (cons unit raw-stamp))`.
(def (epoch-scan-units-batch! (paths : :list)
                              unit-index: (unit-index #f)
                              prelude-cache: (prelude-cache #f)
                              dir-pkg-cache: (dir-pkg-cache #f)
                              now: (now (epoch-now-seconds)))
  (def local-dir-pkg-cache (or dir-pkg-cache (make-hash-table)))
  (def hits '())
  (def misses '())
  (for-each
    (lambda (path)
      (let* ((st (capture-raw-file-stamp path))
             (row (and st unit-index (hash-get unit-index path))))
        (if (and row (index-row-matches-stamp? row st now))
          (set! hits (cons (cons path (cons (index-row->unit row) st)) hits))
          (set! misses (cons (cons path st) misses)))))
    paths)
  (def (lex-one pair)
    (let* ((path (car pair))
           (st (cdr pair))
           (src (default-read-source-text path))
           (lex (lex-scan-source-text src)))
      (vector path st src lex)))
  (def miss-count (length misses))
  (def smp-cores
    (with-catch (lambda (_) 1)
      (lambda () (##current-vm-processor-count))))
  (def lexed
    (if (and (fx>= miss-count 8) (fx> smp-cores 1))
      (let* ((worker-count (fxmin (fxmin smp-cores 8) (fxquotient miss-count 4)))
             (work-vec (list->vector misses))
             (total (vector-length work-vec))
             (out-vec (make-vector total #f))
             (chunk (fxquotient (fx+ total (fx- worker-count 1)) worker-count))
             (threads
              (let mk ((w 0) (acc '()))
                (let ((lo (fx* w chunk)))
                  (if (or (fx>= w worker-count) (fx>= lo total))
                    (reverse acc)
                    (let ((hi (fxmin total (fx+ lo chunk))))
                      (let ((th (make-thread
                                  (lambda ()
                                    (let lp ((idx lo))
                                      (when (fx< idx hi)
                                        (vector-set! out-vec idx (lex-one (vector-ref work-vec idx)))
                                        (lp (fx+ idx 1))))))))
                        (thread-start! th)
                        (mk (fx+ w 1) (cons th acc)))))))))
        (for-each thread-join! threads)
        (vector->list out-vec))
      (map lex-one misses)))
  (def dirty? #f)
  (def scanned
    (map (lambda (item)
           (let* ((path (vector-ref item 0))
                  (st (vector-ref item 1))
                  (src (vector-ref item 2))
                  (lex (vector-ref item 3))
                  (unit (materialize-lex-result path src lex prelude-cache local-dir-pkg-cache)))
             (when (and unit-index st)
               (let ((row (unit->index-row unit st)))
                 (when row
                   (hash-put! unit-index path row)
                   (set! dirty? #t))))
             (cons path (cons unit st))))
         lexed))
  (values (append hits scanned) dirty?))
