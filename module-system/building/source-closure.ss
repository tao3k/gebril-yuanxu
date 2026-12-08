;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; This owner deliberately imports only the Gerbil. It can discover the Core
;;; build-tool closure before any application Module has been compiled.
(import (only-in :gerbil/expander core-import-module current-expander-context make-top-context
                 current-expander-module-import expander-context-id expander-context-table
                 core-read-module/sexp core-resolve-library-module-path
                 module-context? module-context-import module-context-path module-context-export
                 core-context-prelude prelude-context? prelude-context-import
                 prelude-context-path __module-registry
                 module-import? module-import-source module-export? module-export-context
                 module-export-name module-export-phi module-export-key
                 import-set? import-set-source syntax-binding? import-binding?
                 syntax->datum syntax-e)
        (only-in :gerbil/runtime/gambit current-readtable)
        (only-in :gerbil/runtime/syntax __*readtable*)
        (only-in "./source-package.ss" module-build-source-path module-build-library-source-path module-build-import-identity package-prelude-identity))
(export yuanxu-bootstrap-spec for-each-build-module build-module-dependencies
        yuanxu-bootstrap-contexts yuanxu-reader-contexts
        package-library-spec package-library-spec/source-context
        package-static-library-closure
        call-with-source-closure-registry
        call-with-build-expansion-accounting
        call-with-build-stage)

;; Evict temporary .ss module contexts added or shadowing compiled .ssi
;; entries during a closure walk, restoring canonical .ssi entries once the
;; walk finishes (unless keep? returns #t, e.g. for exe: targets that retain
;; borrowed contexts for loader generation).
(def (call-with-source-closure-registry (keep? : :procedure) (action : :procedure))
  (let ((registry-before (hash-copy __module-registry)))
    (dynamic-wind
      void
      action
      (lambda ()
        (unless (keep?)
          (let ((evicted (make-hash-table-eq))
                (keys (hash-keys __module-registry)))
            (for-each
              (lambda (key)
                (cond
                  ((hash-key? registry-before key)
                   (let ((prev (hash-ref registry-before key))
                         (cur (hash-get __module-registry key)))
                     (unless (eq? prev cur)
                       (when (and (module-context? cur)
                                  (string? (module-context-path cur))
                                  (string-suffix? ".ss" (module-context-path cur)))
                         (hash-put! evicted cur #t)
                         (hash-put! __module-registry key prev)))))
                  (else
                   (let (cur (hash-get __module-registry key))
                     (when (and (module-context? cur)
                                (string? (module-context-path cur))
                                (string-suffix? ".ss" (module-context-path cur)))
                       (hash-put! evicted cur #t)
                       (hash-remove! __module-registry key))))))
              keys)
            (unless (zero? (hash-length evicted))
              (for-each
                (lambda (key)
                  (when (hash-key? evicted key)
                    (hash-remove! __module-registry key)))
                (hash-keys __module-registry)))))))))

(def (call-with-build-stage (stage : :symbol) (action : :procedure))
  (def verbosity (string->number (getenv "GERBIL_BUILD_VERBOSE" "0")))
  (if (and verbosity (>= verbosity 2))
    (begin
      (displayln "BUILD-STAGE " stage " enter at=" (real-time)) (force-output)
      (begin0 (action)
        (displayln "BUILD-STAGE " stage " return at=" (real-time)) (force-output)))
    (action)))

;; Diagnostic census of Gerbil's real registered contexts, not import request
;; counts. No source is imported, evaluated or approved by this observation.
;; Enable with the existing build verbosity; ordinary builds pay no census cost.
(def (call-with-build-expansion-accounting (stage : :symbol) (action : :procedure))
  (def verbosity (string->number (getenv "GERBIL_BUILD_VERBOSE" "0")))
  (if (not (and verbosity (>= verbosity 2))) (action)
    (let ((before (make-hash-table-eq)) (created (make-hash-table-eq)))
      (hash-for-each (lambda (_key value)
                       (when (module-context? value)
                         (hash-put! before value #t)
                         ;; Symbols and native context objects are disjoint
                         ;; keys. This phase-local census is diagnostic ONLY;
                         ;; never resolve or authorize an import from it.
                         (let (identity (expander-context-id value))
                           (when (symbol? identity) (hash-put! before identity value))))) __module-registry)
      (when (eq? stage 'std-make)
        (displayln "BUILD-STAGE std-make enter at=" (real-time))
        (force-output))
      (begin0 (action)
        (hash-for-each
          (lambda (_key value)
            (when (and (module-context? value) (not (hash-key? before value)))
              (hash-put! created value #t))) __module-registry)
        (write (list 'BUILD-EXPANSION stage (hash-length created))) (newline)
        (let ((mirrors 0) (samples 0))
          (hash-for-each
            (lambda (context _present)
              (let* ((identity (expander-context-id context))
                     (previous (hash-get before identity)))
                (when (module-context? previous) (set! mirrors (+ mirrors 1)))
                (when (< samples 6)
                  (set! samples (+ samples 1))
                  (write (list 'BUILD-CONTEXT-SAMPLE stage identity (module-context-path context)
                               (and (module-context? previous) (module-context-path previous))))
                  (newline)))) created)
          (write (list 'BUILD-CONTEXT-MIRRORS stage mirrors)) (newline))
        (force-output)))))

;; Project an explicitly selected package's actual runtime import graph. This
;; function does not discover roots, load their runtime, or execute a build.
;; std/make retains dependency/currentness/compilation ownership.
(def (package-library-spec (root : :string) (package : :symbol) (entries : :list)
                          admit-context: (admit-context void)
                          exclude: (excluded '()))
  (library-spec root package entries admit-context excluded identity (make-hash-table-eq)))

(def (package-library-spec/source-context (root : :string) (package : :symbol) (entries : :list) (admit-context : :procedure) (source-context : :procedure)
                                          seen: (seen (make-hash-table-eq)))
  (def importer (current-expander-module-import))
  ;; Resolve this package before expansion can execute an obsolete native
  ;; initializer. The normal resolver authenticates the source header; the
  ;; caller's admission and import hook remain active.
  (parameterize
      ((current-expander-module-import
        (lambda (path (reload? #f))
          (def identity (module-build-import-identity path))
          (def source (and identity (module-build-library-source-path identity root)))
          (importer (or source path) reload?))))
    (library-spec root package entries admit-context '() source-context seen)))

(def (library-spec root package entries admit-context excluded source-context seen)
  (using ((root : :string) (package : :symbol) (entries : :list) (admit-context : :procedure) (excluded : :list) (source-context : :procedure) (seen :~ hash-table?))
    (def prefix (string-append (symbol->string package) "/"))
  (def language (package-prelude-identity root))
  (def paths (make-hash-table))
  (def targets '())
  (def verbosity (string->number (getenv "GERBIL_BUILD_VERBOSE" "0")))
  (def started (and verbosity (>= verbosity 2) (real-time)))
  (when started
    (displayln "BUILD-STAGE library-spec enter at=" started) (force-output))
  (def (visit context)
    (admit-context context)
    (let* ((identity (expander-context-id context))
           (name (and (symbol? identity) (symbol->string identity))))
      (when (and name (or (eq? identity language) (string-prefix? prefix name)))
        (let (relative (if (eq? identity language) "prelude"
                          (substring name (string-length prefix) (string-length name))))
          (unless (or (member relative excluded) (hash-key? paths relative))
            (hash-put! paths relative #t)
            (set! targets (cons relative targets)))))))
  (call-with-build-expansion-accounting 'library-spec
    (lambda ()
      (for-each
        (lambda (file)
          (walk-build-modules (core-import-module (path-expand file root)) visit seen
            (lambda (_) #t) source-context))
        entries)))
  (when started
    (displayln "BUILD-STAGE library-spec return at=" (real-time)
               " seconds=" (- (real-time) started) " targets=" (length targets))
    (force-output))
  (reverse targets)))

;; ---------------------------------------------------------------------------
;; Static S-exp Library Closure (O(V+E), zero full-body macro expansion unless
;; a module actually invokes a potentially import-generating macro or custom
;; prelude). Uses Gerbil's official `core-read-module/sexp` directly — zero
;; cross-invocation cache, zero custom loader, zero `.ssi` requirement for
;; local/selected source modules.
;; ---------------------------------------------------------------------------

(def +standard-safe-preludes+
  '(:gerbil/core
    :gerbil/polydactyl
    :tao3k/yuanxu/prelude
    :tao3k/yuanxu/lang
    :tao3k/yuanxu/module-system/source/module-prelude
    :tao3k/yuanxu/module-system/source/config-prelude))

(def +safe-non-import-top-heads+
  '(import export include %#include extern declare begin %#begin
    begin-syntax %#begin-syntax begin-annotation begin-foreign
    cond-expand %#cond-expand module %#module
    def define defvalues defstruct defclass defmethod definterface defgeneric
    defsyntax defrules defrule defalias defmacro define-syntax define-values
    define-record-type deftype definline defconst defcall-actor defproto
    define-type .def .defgeneric .defmethod .define-method-combination .defmethod-bundle
    interface implement @implement
    let let* letrec let-values let*-values when unless if cond case set!
    for-each do parameterize with-catch using provide void values error displayln))

(def +macro-def-heads+
  '(defsyntax defrules defrules* defrule defmacro define-syntax define-macro
    defsyntax-call defsyntax/unhygienic))

(def +import-expander-def-heads+
  '(defsyntax-for-import defsyntax-for-import-export))

(def +import-risk-symbols+
  '(import %#import import-module eval-syntax))

(def (datum-contains-any? x syms)
  (cond
   ((symbol? x) (and (memq x syms) #t))
   ((pair? x) (or (datum-contains-any? (car x) syms) (datum-contains-any? (cdr x) syms)))
   ((vector? x)
    (let lp ((i 0) (n (vector-length x)))
      (and (< i n) (or (datum-contains-any? (vector-ref x i) syms) (lp (+ i 1) n)))))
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
  (let* ((base (if (string-suffix? ".ss" rel) rel (string-append rel ".ss"))))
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
    (call-with-input-file path
      (lambda (port)
        (let lp ((acc '()))
          (let ((form (read port)))
            (if (eof-object? form)
              (reverse acc)
              (lp (cons form acc)))))))))

(def (join-group-import prefix sub)
  (let ((p (cond ((symbol? prefix) (symbol->string prefix))
                 ((string? prefix) prefix)
                 (else #f)))
        (s (cond ((symbol? sub) (symbol->string sub))
                 ((string? sub) sub)
                 (else #f))))
    (and p s
         (let ((joined (if (and (> (string-length p) 0)
                                (char=? (string-ref p (- (string-length p) 1)) #\/))
                         (string-append p s)
                         (string-append p "/" s))))
           (if (and (> (string-length joined) 0) (char=? (string-ref joined 0) #\:))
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
         ((and (> (string-length s) 1) (char=? (string-ref s 0) #\:))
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
         (for-each (lambda (sub) (walk sub 'all #f (+ p 1))) (cdr s)))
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
         ;; Unrecognized import expander macro — fall back soundly.
         (mark-dynamic!))))
     (else (mark-dynamic!))))
  (walk spec 'all #f phi))

;; Pure S-exp scan of one `.ss` source file authenticated via Gerbil's own
;; `core-read-module/sexp`. Returns a vector:
;;   #(identity prelude deps unknown-heads local-import-macro? dynamic-import? reexports-imports?)
(def (scan-static-module-source canonical)
  (let-values (((prelude identity _namespace body) (core-read-module/sexp canonical)))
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
    (when prelude
      (cond
       ((symbol? prelude)
        (let ((ps (symbol->string prelude)))
          (let ((colon-sym (if (and (> (string-length ps) 0) (char=? (string-ref ps 0) #\:))
                             prelude
                             (string->symbol (string-append ":" ps)))))
            (add-dep! (vector colon-sym 'all #f 0))
            (unless (memq colon-sym +standard-safe-preludes+)
              (set! dynamic-import? #t)))))
       ((string? prelude)
        (add-dep! (vector (resolve-rel-ss-path prelude (path-directory canonical)) 'all #f 0))
        (set! dynamic-import? #t))
       (else (set! dynamic-import? #t))))
    (def (walk-forms forms dir)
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
                 ((or (eq? head 'export) (eq? head '%#export))
                  (when (datum-contains-any? (cdr form) '(import:))
                    (set! reexports-imports? #t)))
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
        forms))
    (walk-forms (if (list? body) body '()) (path-directory canonical))
    (vector identity prelude (reverse deps) unknown-heads local-import-macro? dynamic-import? reexports-imports?)))

;; Check whether a precompiled foreign `.ssi` module exports `sym` as a phase-0
;; syntax/macro binding. Never expands uncompiled foreign `.ss` sources: if no
;; `.ssi` exists, conservatively returns `#t` so the caller falls back safely.
(def (foreign-ssi-exports-macro? mod-sym sym ssi-cache)
  (let* ((ctx (if (hash-key? ssi-cache mod-sym)
                (hash-ref ssi-cache mod-sym)
                (let ((resolved (with-catch (lambda (_) #f)
                                  (lambda () (core-resolve-library-module-path mod-sym)))))
                  (let ((c (and (string? resolved) (string-suffix? ".ssi" resolved)
                                (with-catch (lambda (_) #f)
                                  (lambda () (core-import-module mod-sym))))))
                    (hash-put! ssi-cache mod-sym (or c 'uncompiled))
                    (or c 'uncompiled))))))
    (if (not (module-context? ctx))
      #t
      (let lp ((es (module-context-export ctx)))
        (cond
         ((null? es) #f)
         ((and (eq? (module-export-name (car es)) sym) (= (module-export-phi (car es)) 0))
          (let* ((e (car es))
                 (owner (module-export-context e))
                 (tbl (and owner (expander-context-table owner)))
                 (b (and tbl (hash-get tbl (module-export-key e)))))
            (or (not b) (syntax-binding? b) (import-binding? b))))
         (else (lp (cdr es))))))))

;; Check whether any foreign phase-0 import spec in `foreign-deps` could bind
;; any of `unknown-heads` to a macro.
(def (foreign-deps-may-export-macro? foreign-deps unknown-heads ssi-cache)
  (ormap
    (lambda (dep)
      (let ((mod-sym  (vector-ref dep 0))
            (kind     (vector-ref dep 1))
            (bindings (vector-ref dep 2))
            (phi      (vector-ref dep 3)))
        (and (= phi 0)
             (symbol? mod-sym)
             (let ((ms (symbol->string mod-sym)))
               ;; Gerbil core/std libraries never synthesize local package imports.
               (and (not (string-prefix? ":gerbil/" ms))
                    (not (string-prefix? ":std/" ms))
                    (ormap
                      (lambda (head)
                        (case kind
                          ((only)
                           (let ((hit (assq head bindings)))
                             (and hit (foreign-ssi-exports-macro? mod-sym (cdr hit) ssi-cache))))
                          ((except)
                           (and (not (memq head bindings))
                                (foreign-ssi-exports-macro? mod-sym head ssi-cache)))
                          ((prefix)
                           (let ((hs (symbol->string head)))
                             (and (string-prefix? bindings hs)
                                  (foreign-ssi-exports-macro?
                                    mod-sym
                                    (string->symbol (substring hs (string-length bindings) (string-length hs)))
                                    ssi-cache))))
                          ((rename)
                           (let ((hit (assq head bindings)))
                             (foreign-ssi-exports-macro? mod-sym (if hit (cdr hit) head) ssi-cache)))
                          (else
                           (foreign-ssi-exports-macro? mod-sym head ssi-cache))))
                      unknown-heads))))))
    foreign-deps))

;; Static-first postorder source closure for build projection (`O(V+E)`).
;; Authenticates every reached local/selected `.ss` via `core-read-module/sexp`,
;; walks its syntactic import/include graph without macro expansion, and falls
;; back to `core-import-module` ONLY for individual modules that invoke a risky
;; local macro, foreign macro, custom prelude, or dynamic `(eval: ...)` import.
;;
;; `resolve-package`: `(identity -> (cons expected-canonical-path payload) | #f)`
;; `admit-source!`:   `(identity canonical-path payload -> void)` (postorder)
;; `on-external!`:    `(colon-symbol -> void)` for foreign non-gerbil/std roots
;; `scan-memo`:       invocation-local hash-table (path -> scan-vec), never persisted
(def (package-static-library-closure (root : :string) (package : :symbol) (entries : :list)
                                     (resolve-package : :procedure)
                                     (admit-source! : :procedure)
                                     seen: (seen (make-hash-table))
                                     scan-memo: (scan-memo (make-hash-table))
                                     risk-memo: (risk-memo (make-hash-table))
                                     ssi-cache: (ssi-cache (make-hash-table-eq))
                                     on-external!: (on-external! void))
  (def prefix (string-append (symbol->string package) "/"))
  (def language (package-prelude-identity root))
  (def paths (make-hash-table))
  (def targets '())
  (def static-count 0)
  (def expanded-count 0)
  (def verbosity (string->number (getenv "GERBIL_BUILD_VERBOSE" "0")))
  (def started (and verbosity (>= verbosity 2) (real-time)))
  (when started
    (displayln "BUILD-STAGE library-spec enter (static) at=" started) (force-output))
  (def (scan-file canonical)
    (or (hash-get scan-memo canonical)
        (let ((rec (scan-static-module-source canonical)))
          (hash-put! scan-memo canonical rec)
          rec)))
  (def (note-external! mod-sym)
    (when (symbol? mod-sym)
      (let ((ms (symbol->string mod-sym)))
        (when (and (> (string-length ms) 1)
                   (char=? (string-ref ms 0) #\:)
                   (not (string-prefix? ":gerbil/" ms))
                   (not (string-prefix? ":std/" ms)))
          (on-external! mod-sym)))))
  (def (resolve-dep-local dep)
    (let ((target (vector-ref dep 0)))
      (cond
       ((symbol? target)
        (let* ((s (symbol->string target))
               (id (and (> (string-length s) 1) (char=? (string-ref s 0) #\:)
                        (string->symbol (substring s 1 (string-length s)))))
               (resolved (and id (resolve-package id))))
          (if resolved
            (values (car resolved) id (cdr resolved))
            (values #f #f #f))))
       ((string? target)
        (if (file-exists? target)
          (let* ((rec (scan-file target))
                 (id (vector-ref rec 0))
                 (resolved (and (symbol? id) (resolve-package id))))
            (if resolved
              (values (car resolved) id (cdr resolved))
              (values #f #f #f)))
          (values #f #f #f)))
       (else (values #f #f #f)))))
  (def (expand-fallback-deps canonical)
    (set! expanded-count (+ expanded-count 1))
    (def importer (current-expander-module-import))
    (def direct-local '())
    (def direct-foreign '())
    (parameterize
        ((current-expander-module-import
          (lambda (path (reload? #f))
            (def id (module-build-import-identity path))
            (def resolved (and id (resolve-package id)))
            (importer (if resolved (car resolved) path) reload?))))
      (let ((ctx (core-import-module canonical)))
        (for-each
          (lambda (raw)
            (let* ((c0 (build-module-context raw))
                   (c (if (prelude-context? c0) (runtime-prelude-owner c0) c0)))
              (when (module-context? c)
                (let* ((cid (expander-context-id c))
                       (resolved (and (symbol? cid) (resolve-package cid))))
                  (if resolved
                    (set! direct-local (cons (car resolved) direct-local))
                    (when (symbol? cid)
                      (set! direct-foreign
                        (cons (string->symbol (string-append ":" (symbol->string cid)))
                              direct-foreign))))))))
          (build-module-dependencies ctx))))
    (values (reverse direct-local) (reverse direct-foreign)))
  ;; Returns `#t` if this module (or any transitive local dependency) has import-macro-risk?.
  (def (visit-path! raw-path)
    (let ((canonical (path-normalize raw-path)))
      (if (hash-key? seen canonical)
        (hash-ref risk-memo canonical #f)
        (begin
          (hash-put! seen canonical #t)
          (let* ((rec (scan-file canonical))
                 (identity (vector-ref rec 0))
                 (deps (vector-ref rec 2))
                 (unknown-heads (vector-ref rec 3))
                 (local-macro-risk? (vector-ref rec 4))
                 (dynamic-import? (vector-ref rec 5))
                 (reexports-imports? (vector-ref rec 6))
                 (resolved (and (symbol? identity) (resolve-package identity))))
            (if (not resolved)
              #f
              (let ((expected-path (car resolved))
                    (payload (cdr resolved)))
                (unless (equal? expected-path canonical)
                  (error "public library compiler source differs from declared package"
                         identity expected-path canonical))
                (set! static-count (+ static-count 1))
                (let ((any-dep-risk? local-macro-risk?)
                      (missing-rel? #f)
                      (foreign-deps '()))
                  (for-each
                    (lambda (dep)
                      (let-values (((dep-path _dep-id _dep-pay) (resolve-dep-local dep)))
                        (if dep-path
                          (when (visit-path! dep-path)
                            (set! any-dep-risk? #t))
                          (let ((raw-target (vector-ref dep 0)))
                            (set! foreign-deps (cons dep foreign-deps))
                            (cond
                             ((symbol? raw-target)
                              (note-external! raw-target))
                             ((and (string? raw-target) (file-exists? raw-target))
                              (let ((eid (vector-ref (scan-file raw-target) 0)))
                                (when (symbol? eid)
                                  (note-external!
                                    (string->symbol (string-append ":" (symbol->string eid)))))))
                             ((string? raw-target)
                              (set! missing-rel? #t)))))))
                    deps)
                  ;; If this local module re-exports imported bindings from a non-gerbil/std
                  ;; foreign module (and is not itself a standard safe prelude), propagate
                  ;; macro-risk so downstream callers with unknown form heads fall back soundly.
                  (when (and reexports-imports?
                             (not (memq (string->symbol (string-append ":" (symbol->string identity)))
                                        +standard-safe-preludes+))
                             (ormap (lambda (dep)
                                      (let ((t (vector-ref dep 0)))
                                        (and (symbol? t)
                                             (let ((ms (symbol->string t)))
                                               (and (not (string-prefix? ":gerbil/" ms))
                                                    (not (string-prefix? ":std/" ms)))))))
                                    foreign-deps))
                    (set! any-dep-risk? #t))
                  ;; Sound fallback ONLY when a module has dynamic imports/custom prelude,
                  ;; an unresolved relative import, or invokes an unknown top-level form
                  ;; backed by a risky local macro or a foreign macro binding.
                  (when (or dynamic-import?
                            missing-rel?
                            (and (pair? unknown-heads)
                                 (or any-dep-risk?
                                     (foreign-deps-may-export-macro? foreign-deps unknown-heads ssi-cache))))
                    (let-values (((extra-local extra-foreign) (expand-fallback-deps canonical)))
                      (for-each (lambda (p)
                                  (when (visit-path! p)
                                    (set! any-dep-risk? #t)))
                                extra-local)
                      (for-each note-external! extra-foreign)))
                  (hash-put! risk-memo canonical any-dep-risk?)
                  (admit-source! identity canonical payload)
                  (let ((name (symbol->string identity)))
                    (when (or (eq? identity language) (string-prefix? prefix name))
                      (let ((relative (if (eq? identity language) "prelude"
                                        (substring name (string-length prefix) (string-length name)))))
                        (unless (hash-key? paths relative)
                          (hash-put! paths relative #t)
                          (set! targets (cons relative targets))))))
                  any-dep-risk?))))))))
  (for-each (lambda (file) (visit-path! (path-expand file root))) entries)
  (when started
    (displayln "BUILD-STAGE library-spec return (static) at=" (real-time)
               " seconds=" (- (real-time) started)
               " static=" static-count " expanded=" expanded-count
               " targets=" (length targets))
    (force-output))
  (reverse targets))

(def (for-each-build-module root (visit : :procedure)
                           (seen (make-hash-table-eq))
                           (descend? : :procedure := (lambda (_context) #t)))
  (walk-build-modules root visit seen descend? identity))

(def (build-module-context value)
    (cond
     ((module-import? value) (build-module-context (module-import-source value)))
     ((module-export? value) (build-module-context (module-export-context value)))
     ((import-set? value) (build-module-context (import-set-source value)))
     (else value)))
(def (build-module-dependencies (context :~ module-context?))
    (let* ((prelude (core-context-prelude context))
           (imports (module-context-import context)))
      (if (and (prelude-context? prelude) (expander-context-id prelude))
        (cons prelude imports) imports)))

(def (walk-build-modules root visit seen descend? source-context)
  ;; A caller walking several already imported roots may share this traversal's
  ;; visited set. It never survives an independent closure request.
  ;; Hoist the live frame into tail-call arguments. Repeated aliases previously
  ;; allocated a new frame/spine even when their owner was already seen. Suspend
  ;; only when descending into a NEW context; no runtime metadata is mutated.
  ;; Postorder, shared seen identity, callbacks and continuation behavior remain
  ;; unchanged. No topology or successful check survives this invocation.
  (using ((visit : :procedure) (seen :~ hash-table?) (descend? : :procedure) (source-context : :procedure))
    (let walk ((pending (list root)) (after #f) (frames '()))
    (if (null? pending)
      (begin
        (when after (visit after))
        (when (pair? frames)
          (walk (caar frames) (cdar frames) (cdr frames))))
      (let (context (build-module-context (car pending)))
        (cond
         ((hash-key? seen context)
          (walk (cdr pending) after frames))
         ((prelude-context? context)
          (hash-put! seen context #t)
          (walk (cons (runtime-prelude-owner context) (cdr pending)) after frames))
         ((module-context? context)
          (let (value (source-context context))
            (cond
             ((eq? value context)
              (hash-put! seen value #t)
              (if (descend? value)
                (walk (build-module-dependencies value) value (cons (cons (cdr pending) after) frames))
                (begin (visit value) (walk (cdr pending) after frames))))
             ((prelude-context? value)
              (hash-put! seen context #t)
              (if (hash-key? seen value)
                (walk (cdr pending) after frames)
                (begin
                  (hash-put! seen value #t)
                  (walk (cons (runtime-prelude-owner value) (cdr pending)) after frames))))
             ((module-context? value)
              (hash-put! seen context #t)
              (if (hash-key? seen value)
                (walk (cdr pending) after frames)
                (begin
                  (hash-put! seen value #t)
                  (if (descend? value)
                    (walk (build-module-dependencies value) value (cons (cons (cdr pending) after) frames))
                    (begin (visit value) (walk (cdr pending) after frames))))))
             (else
              (hash-put! seen context #t)
              (walk (cdr pending) after frames)))))
         (else (walk (cdr pending) after frames))))))))

(def (runtime-prelude-owner prelude)
  ;; Gerbil also constructs preludes directly, without registering the reverse
  ;; association made by core-module->prelude-context. Its constructor retains
  ;; the exact ordered module exports in the import payload. Check that complete
  ;; association rather than guessing an owner from one exported binding.
  ;; Neither path imports a module, initializes a language or adds a registry.
  ;; Path/ID hits are only candidates: source and compiled contexts can share
  ;; an ID, and reload can replace the path entry while the old context lives.
  (using (prelude :~ prelude-context?)
    (def (owns? context) => :boolean
    (if (and (module-context? context)
             (eq? (hash-get __module-registry context) prelude))
      #t #f))
  (def (payload-owner)
    (let (imports (prelude-context-import prelude))
      (and (pair? imports) (andmap module-import? imports)
           (let (exports (map module-import-source imports))
             (and (andmap module-export? exports)
                  (let (context (module-export-context (car exports)))
                    (and (module-context? context)
                         (eq? (expander-context-id context) (expander-context-id prelude))
                         (equal? (module-context-path context) (prelude-context-path prelude))
                         (let (declared (module-context-export context))
                           (and (= (length exports) (length declared))
                                (andmap (lambda (entry expected)
                                          (and (eq? entry expected)
                                               (eq? (module-export-context entry) context)))
                                        exports declared)))
                         context)))))))
  (let ((by-path (hash-get __module-registry (prelude-context-path prelude)))
        (by-id (hash-get __module-registry (expander-context-id prelude))))
    (cond ((owns? by-path) by-path)
          ((owns? by-id) by-id)
          (else
           (or (payload-owner)
               (let/cc found
                 (hash-for-each
                   (lambda (context registered)
                     (when (and (eq? registered prelude) (module-context? context))
                       (found context))) __module-registry)
                 (error "prelude has no runtime module association" (expander-context-id prelude)))))))))
;; Empty only-in imports do not survive Gerbil's compiled graph. The reader
;; emits these role languages, so both paths retain their actual Contexts.
(def role-language-roots '(:tao3k/yuanxu/module-system/source/module-prelude
                           :tao3k/yuanxu/module-system/source/config-prelude))
;; Published Modules remain selected dependencies. These shared library roots
;; keep their native value identities in both the reader and source bootstrap.
(def shared-library-roots
  '(:tao3k/yuanxu/graph/types-core
    :tao3k/yuanxu/graph/algorithms
    :tao3k/yuanxu/profile-composition/module-prototype-syntax
    :tao3k/yuanxu/admission/source
    :tao3k/yuanxu/configuration/diagnostics
    :tao3k/yuanxu/types/ports))
(def bootstrap-roots
  (append '(:tao3k/yuanxu/module-system/building/build-projection)
          role-language-roots
          '(:tao3k/yuanxu/module-system/building/interface
            :tao3k/yuanxu/module-system/building/configuration-source)
          shared-library-roots))
(def reader-roots
  (append '(:tao3k/yuanxu/module-system/source/reader) role-language-roots shared-library-roots))
(def (yuanxu-bootstrap-contexts (observe-context : :procedure := void))
  (collect-bootstrap-contexts bootstrap-roots observe-context))
(def (yuanxu-reader-contexts (observe-context : :procedure))
  (collect-bootstrap-contexts reader-roots observe-context))
(def (collect-bootstrap-contexts root-names observe-context)
  ;; Finish runtime imports before sharing DFS state. No observation window or
  ;; successful source check crosses a macro/initializer boundary here.
  (using ((root-names : :list) (observe-context : :procedure))
    (def verbosity (string->number (getenv "GERBIL_BUILD_VERBOSE" "0")))
  (def trace? (and verbosity (>= verbosity 2)))
  (def (import-root name)
    (using (name : :symbol)
      (let ((registered (and trace? (hash-get __module-registry name)))
          (started (and trace? (real-time))))
      (let (context (core-import-module name))
        (when trace?
          (write (list 'BUILD-BOOTSTRAP-ROOT name
                       (if (eq? context registered) 'registered 'resolved)
                       (- (real-time) started)
                       (expander-context-id context) (module-context-path context)))
          (newline) (force-output))
        context))))
  (def roots
    (call-with-build-stage 'compiler-tool-imports
      (lambda () (map import-root root-names))))
  (def ids (make-hash-table))
  (def seen (make-hash-table-eq))
  (call-with-build-stage 'compiler-tool-catalog
    (lambda ()
      (for-each
        (lambda (name root)
          (when trace?
            (write (list 'BUILD-BOOTSTRAP-COVERAGE name (hash-key? seen root)))
            (newline))
          (for-each-build-module root
            (lambda (context)
              ;; Retain each actual context even when source and compiled
              ;; interfaces declare the same identity.
              (observe-context context)
              (hash-put! ids (expander-context-id context) context))
            seen))
        root-names roots)))
  ids))
(def (yuanxu-bootstrap-spec core-root)
  (using (core-root :~ string?)
    (let* ((root (string-append (path-strip-trailing-directory-separator (path-normalize core-root)) "/")) (seen (make-hash-table)) (rows '())
           (gerbil-import (current-expander-module-import)))
      (def (source-for context)
        (module-build-source-path context root))
      (def (visit context)
        (let (source (source-for context))
          (when (and source (not (hash-key? seen source)))
            (hash-put! seen source #t)
            (set! rows (cons `(gxc: ,(path-strip-extension (substring source (string-length root) (string-length source)))) rows)))))
      (parameterize
          ((current-expander-context (make-top-context))
           (current-expander-module-import
            (lambda (path (reload? #f))
              (let* ((context (gerbil-import path reload?)) (source (source-for context)))
                (if (and source (not (equal? (path-normalize source) (path-normalize (module-context-path context)))))
                  (gerbil-import source reload?) context)))))
        (let (walk-seen (make-hash-table-eq))
          (for-each
            (lambda (identity)
              (let (source (source-for (gerbil-import identity)))
                (unless source (error "compiler source unavailable" identity root))
                (for-each-build-module
                  (core-import-module source) visit walk-seen)))
            bootstrap-roots)))
      (reverse rows))))
