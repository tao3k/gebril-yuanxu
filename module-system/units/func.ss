;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; Declarative AST inspection, role validation, and zero-tempfile dynamic
;;; build.ss evaluation for the V2 Units domain.
(import (runtime: :clan/poo/object)
        (only-in :gerbil/runtime/gambit current-readtable)
        (only-in :gerbil/runtime/syntax __*readtable*)
        (only-in :gerbil/expander
                 core-import-module core-module->prelude-context
                 make-module-context core-expand-module-body
                 current-expander-context current-expander-path
                 current-expander-phi current-expander-marks
                 current-expander-compile current-expander-eval
                 eval-syntax call-with-input-source-file read-syntax)
        (only-in :std/list/list any filter filter-map)
        (only-in :tao3k/yuanxu/module-system/epoch/cache
                 capture-raw-file-stamp read-file-bytes-fast)
        (only-in :tao3k/yuanxu/module-system/epoch/objects
                 epoch-watch-file! epoch-watch-dir! epoch-watch-absent!)
        (only-in :tao3k/yuanxu/module-system/source/role-forms
                 module-build-role-kind module-build-static-spec
                 module-feature-interface?)
        (only-in :tao3k/yuanxu/module-system/building/program-products
                 make-target?))
(export read-source-datums-fast
        parse-declarative-module-interface
        parse-declarative-feature-interface
        pure-build-script-forms?
        discover-module-role-files
        validate-role-dependency-direction!
        eval-isolated-build-script)

(def +safe-declarative-preludes+
  '(:gerbil/core
    :tao3k/yuanxu/prelude
    :tao3k/yuanxu/lang
    :tao3k/yuanxu/module-system/source/module-prelude))

(def +forbidden-declarative-core-slots+
  '(projections: build-entries: program-entry: program-runtime-imports:
    external-packages: build:))

(def +ordered-module-roles+
  '(types func objects config interface))

(def (read-source-text-fast (path : :string)) => :string
  (with-catch
    (lambda (_) (call-with-input-source-file path (lambda (p) (read-line p #f))))
    (lambda () (utf8->string (read-file-bytes-fast path)))))

(def (read-source-datums-fast (path : :string) (text #f))
  (let ((src (or text (read-source-text-fast path))))
    (parameterize ((current-readtable __*readtable*))
      (call-with-input-string src
        (lambda (port)
          (let lp ((acc '()))
            (let ((form (read port)))
              (if (eof-object? form)
                (reverse acc)
                (lp (cons form acc))))))))))

(def (quoted-symbol-val expr)
  (match expr
    (['quote (? symbol? s)] s)
    (else #f)))

(def (quoted-symbol-list-val expr)
  (match expr
    (['quote (? list? xs)] (and (andmap symbol? xs) xs))
    ((? null?) '())
    (else #f)))

;; Inspect a literal `(.o ...)` core specification for build-spec neutrality.
;; Returns #t iff `core-expr` is a literal `(.o kw: val ...)` with NO
;; inheritance (`::`) and NO build/program projection slots.
(def (declarative-core-expr? core-expr) => :boolean
  (if (match core-expr
        (['.o . slots]
         (let lp ((rest slots))
           (cond
            ((null? rest) #t)
            ((or (null? (cdr rest)) (not (keyword? (car rest)))) #f)
            ((memq (car rest) +forbidden-declarative-core-slots+) #f)
            (else (lp (cddr rest))))))
        (else #f))
    #t #f))

;; Inspect a `features:` slot expression.
;; Returns a list of feature name symbols (possibly empty), or `#f` if inline
;; feature objects or dynamic expressions require full runtime evaluation.
(def (declarative-features-expr expr)
  (cond
   ((equal? expr '(.o)) '())
   ((null? expr) '())
   (else (quoted-symbol-list-val expr))))

;; Parse a pure declarative Module `interface.ss`.
;; Returns `(.o (identity := ...) (tags := ...) (declared-features := ...) (export-name := ...))`
;; or `#f` whenever full runtime reader evaluation is needed.
(def (parse-declarative-module-interface (path : :string) (forms : :list))
  (let loop ((rest forms) (exported #f) (def-form #f))
    (cond
     ((null? rest)
      (and def-form
           (match def-form
             (['.def (? symbol? name) . slots]
              (and (or (not exported) (eq? exported name))
                   (let parse-slots ((s slots) (id #f) (tags '()) (core-ok? #f) (feats #f) (feats-seen? #f))
                     (cond
                      ((null? s)
                       (and id core-ok?
                            (.o (identity := id)
                                (tags := tags)
                                (declared-features := (if feats-seen? feats '()))
                                (export-name := name))))
                      ((or (null? (cdr s)) (not (keyword? (car s)))) #f)
                      (else
                       (let ((kw (car s)) (val (cadr s)) (more (cddr s)))
                         (case kw
                           ((identity:)
                            (let ((sym (quoted-symbol-val val)))
                              (and sym (not id) (parse-slots more sym tags core-ok? feats feats-seen?))))
                           ((tags:)
                            (let ((ts (quoted-symbol-list-val val)))
                              (and ts (parse-slots more id ts core-ok? feats feats-seen?))))
                           ((core:)
                            (and (declarative-core-expr? val)
                                 (parse-slots more id tags #t feats feats-seen?)))
                           ((features:)
                            (let ((fs (declarative-features-expr val)))
                              (and fs (parse-slots more id tags core-ok? fs #t))))
                           ;; Optional descriptive metadata with zero build-spec effect.
                           ((description: doc: summary: version: author: license: category: stability:)
                            (parse-slots more id tags core-ok? feats feats-seen?))
                           ;; Any unrecognized slot (e.g. projections:, program-entry:, build:) -> fallback!
                           (else #f))))))))
             (else #f))))
     ((and (keyword? (car rest)) (pair? (cdr rest))
           (memq (car rest) '(prelude: package: namespace:)))
      (let ((k (car rest)) (v (cadr rest)))
        (if (or (not (eq? k 'prelude:)) (memq v +safe-declarative-preludes+))
          (loop (cddr rest) exported def-form)
          #f)))
     (else
      (match (car rest)
        (['import . _] (loop (cdr rest) exported def-form))
        (['export (? symbol? sym)]
         (if exported #f (loop (cdr rest) sym def-form)))
        (['.def (? symbol? _) . _]
         (if def-form #f (loop (cdr rest) exported (car rest))))
        ;; Any other top-level form (macro, def, cond-expand, .def with @ super) -> fallback!
        (else #f))))))

;; Parse a pure declarative Feature `features/<name>/interface.ss`.
;; Returns `(.o (requires := ...) (implied-modules := ...))` or `#f` for fallback.
(def (parse-declarative-feature-interface (path : :string) (forms : :list))
  (and (module-feature-interface? path forms)
       (let loop ((rest forms) (def-form #f))
         (cond
          ((null? rest)
           (and def-form
                (match def-form
                  (['.def 'Feature . slots]
                   (let parse-slots ((s slots) (reqs '()) (implied '()))
                     (cond
                      ((null? s)
                       (.o (requires := reqs)
                           (implied-modules := implied)))
                      ((or (null? (cdr s)) (not (keyword? (car s)))) #f)
                      (else
                       (let ((kw (car s)) (val (cadr s)) (more (cddr s)))
                         (case kw
                           ((requires:)
                            (let ((rs (quoted-symbol-list-val val)))
                              (and rs (parse-slots more rs implied))))
                           ((implied-modules:)
                            (let ((ms (quoted-symbol-list-val val)))
                              (and ms (parse-slots more reqs ms))))
                           ((refine: contract: description: doc: tags: conflicts: provides:)
                            (parse-slots more reqs implied))
                           ;; projections: or any unknown slot -> fallback to full reader!
                           (else #f)))))))
                  (else #f))))
          ((and (keyword? (car rest)) (pair? (cdr rest))
                (memq (car rest) '(prelude: package: namespace:)))
           (loop (cddr rest) def-form))
          (else
           (match (car rest)
             (['import . _] (loop (cdr rest) def-form))
             (['export 'Feature] (loop (cdr rest) def-form))
             (['.def 'Feature . _]
              (if def-form #f (loop (cdr rest) (car rest))))
             (else #f)))))))

;; Role dependency direction check matching `source/admission.ss` E007.
(def (datum-references-role? datum qualified-name role-str) => :boolean
  (let ((leaf (string-append role-str ".ss"))
        (relative (string-append "./" role-str))
        (suffix (string-append "/" qualified-name "/" role-str)))
    (if (let walk ((d datum))
          (cond
           ((symbol? d)
            (let ((ref (symbol->string d)))
              (or (string=? ref relative) (string-suffix? suffix ref))))
           ((string? d)
            (or (string=? d leaf) (string-suffix? suffix d)))
           ((pair? d) (or (walk (car d)) (walk (cdr d))))
           ((vector? d)
            (let lp ((i 0) (n (vector-length d)))
              (and (fx< i n) (or (walk (vector-ref d i)) (lp (fx+ i 1) n)))))
           (else #f)))
      #t #f)))

(def (validate-role-dependency-direction! (module-name : :symbol) (module-root : :string) role-datums)
  (let* ((trimmed (path-strip-trailing-directory-separator module-root))
         (parent (path-strip-directory (path-strip-trailing-directory-separator (path-directory trimmed))))
         (qualified (string-append parent "/" (symbol->string module-name)))
         (layers '((types objects func config interface build)
                   (func objects config interface build)
                   (objects config interface build)
                   (config interface build)
                   (interface build))))
    (for-each
      (lambda (layer)
        (let* ((source-role (car layer))
               (datums (hash-get role-datums source-role)))
          (when datums
            (for-each
              (lambda (forbidden-role)
                (let ((role-str (symbol->string forbidden-role)))
                  (when (any (lambda (form)
                               (and (pair? form)
                                    (eq? (car form) 'import)
                                    (datum-references-role? (cdr form) qualified role-str)))
                             datums)
                    (error "YUANXU-MODULE-E007 reversed module role dependency"
                           module-name source-role forbidden-role))))
              (cdr layer)))))
      layers)))

;; Discover and validate regular role files inside `module-root`, recording
;; directory/file/absent stamps into `epoch`. Rejects symlinks cleanly.
;; Returns `(values role-sources build-path feature-dir)` where `role-sources`
;; is ordered identically to the standard module role pipeline.
(def (discover-module-role-files (module-root : :string) (epoch :~ object?))
  (let ((dir (path-strip-trailing-directory-separator (path-normalize module-root))))
    (unless (epoch-watch-dir! epoch dir)
      (error "module root is not a regular directory" dir))
    ;; Verify no symlinks in module root directory entries.
    (let ((names (directory-files dir)))
      (for-each
        (lambda (name)
          (let ((p (path-expand name dir)))
            (with-catch (lambda (_) (void))
              (lambda ()
                (when (eq? (file-info-type (file-info p #f)) 'symbolic-link)
                  (error "symlink in module source tree" dir name))))))
        names))
    (def role-sources '())
    (for-each
      (lambda (role)
        (let* ((fname (string-append (symbol->string role) ".ss"))
               (p (path-normalize (path-expand fname dir)))
               (st (capture-raw-file-stamp p)))
          (if st
            (begin
              (epoch-watch-file! epoch p st)
              (set! role-sources (cons p role-sources)))
            (epoch-watch-absent! epoch p))))
      +ordered-module-roles+)
    (let* ((build-p (path-normalize (path-expand "build.ss" dir)))
           (build-st (capture-raw-file-stamp build-p))
           (feat-dir (path-normalize (path-expand "features" dir)))
           (feat-st (epoch-watch-dir! epoch feat-dir)))
      (if build-st
        (epoch-watch-file! epoch build-p build-st)
        (epoch-watch-absent! epoch build-p))
      (unless feat-st
        (epoch-watch-absent! epoch feat-dir))
      (values (reverse role-sources)
              (and build-st build-p)
              (and feat-st feat-dir)))))

;; Cached module-prelude context for zero-tempfile dynamic build.ss evaluation.
(def +cached-module-prelude+ #f)
(def (get-module-prelude-context)
  (or +cached-module-prelude+
      (let ((ctx (core-module->prelude-context
                   (core-import-module ':tao3k/yuanxu/module-system/source/module-prelude))))
        (set! +cached-module-prelude+ ctx)
        ctx)))

;; Pure expression allowlist for speculative in-memory evaluation of dynamic
;; `build.ss` files (e.g. path/cc/ld option assembly). Side-effecting scripts
;; (I/O, mutation, process calls, unknown imports) fail this predicate so V2
;; never speculatively evaluates them before a potential fallback to Layer 3.
(def +pure-build-script-imports+
  '(:clan/poo/object
    :std/source
    :gerbil/core
    :tao3k/yuanxu/prelude
    :tao3k/yuanxu/lang
    :tao3k/yuanxu/module-system/source/module-prelude))

(def +pure-build-script-heads+
  '(.o list cons append string-append
    path-normalize path-expand path-directory path-strip-directory path-strip-extension
    this-source-path this-source-file this-source-directory
    gerbil-path file-exists? getenv
    not equal? eq? eqv? string=? string-prefix? string-suffix? string-contains
    symbol->string string->symbol number->string
    car cdr cadr cddr null? pair? string? symbol? boolean?
    and or if when unless))

(def (pure-build-import-spec? spec) => :boolean
  (if (match spec
        ((? symbol? mod) (and (memq mod +pure-build-script-imports+) #t))
        (['only-in (? symbol? mod) . _] (and (memq mod +pure-build-script-imports+) #t))
        (else #f))
    #t #f))

(def (pure-build-qq? datum env) => :boolean
  (if (cond
       ((not (pair? datum)) #t)
       ((and (memq (car datum) '(unquote unquote-splicing))
             (pair? (cdr datum))
             (null? (cddr datum)))
        (pure-build-expr? (cadr datum) env))
       (else
        (and (pure-build-qq? (car datum) env)
             (pure-build-qq? (cdr datum) env))))
    #t #f))

(def (pure-build-slots? slots env) => :boolean
  (if (let lp ((rest slots))
        (cond
         ((null? rest) #t)
         ((or (null? (cdr rest)) (not (keyword? (car rest)))) #f)
         (else (and (pure-build-expr? (cadr rest) env) (lp (cddr rest))))))
    #t #f))

(def (pure-build-expr? expr env) => :boolean
  (if (cond
       ((or (null? expr) (boolean? expr) (number? expr) (string? expr)
            (char? expr) (keyword? expr) (symbol? expr))
        #t)
       ((not (pair? expr)) #f)
       (else
        (match expr
          (['quote _] #t)
          (['quasiquote datum] (pure-build-qq? datum env))
          (['.o . slots] (pure-build-slots? slots env))
          (['cond-expand . clauses]
           (andmap (lambda (c)
                     (and (pair? c) (pair? (cdr c))
                          (andmap (lambda (e) (pure-build-expr? e env)) (cdr c))))
                   clauses))
          (['cond . clauses]
           (andmap (lambda (c)
                     (and (pair? c) (pair? (cdr c))
                          (or (eq? (car c) 'else) (pure-build-expr? (car c) env))
                          (andmap (lambda (e) (pure-build-expr? e env)) (cdr c))))
                   clauses))
          (['let (? list? bindings) . body]
           (and (pair? body)
                (let lp ((bs bindings) (new-env env))
                  (if (null? bs)
                    (andmap (lambda (e) (pure-build-expr? e new-env)) body)
                    (match (car bs)
                      ([(and (? symbol? var)) rhs]
                       (and (pure-build-expr? rhs env)
                            (lp (cdr bs) (cons var new-env))))
                      (else #f))))))
          (['let* (? list? bindings) . body]
           (and (pair? body)
                (let lp ((bs bindings) (cur-env env))
                  (if (null? bs)
                    (andmap (lambda (e) (pure-build-expr? e cur-env)) body)
                    (match (car bs)
                      ([(and (? symbol? var)) rhs]
                       (and (pure-build-expr? rhs cur-env)
                            (lp (cdr bs) (cons var cur-env))))
                      (else #f))))))
          ([(? symbol? head) . args]
           (and (or (memq head +pure-build-script-heads+) (memq head env))
                (andmap (lambda (a) (pure-build-expr? a env)) args)))
          (else #f))))
    #t #f))

(def (pure-build-script-forms? (forms : :list)) => :boolean
  (if (let lp ((rest forms) (env '()))
        (cond
         ((null? rest) #t)
         ((and (keyword? (car rest)) (pair? (cdr rest))
               (memq (car rest) '(prelude: package: namespace:)))
          (lp (cddr rest) env))
         (else
          (match (car rest)
            (['import . specs]
             (and (andmap pure-build-import-spec? specs)
                  (lp (cdr rest) env)))
            (['export . _]
             (lp (cdr rest) env))
            (['def (? symbol? name) rhs]
             (and (pure-build-expr? rhs env)
                  (lp (cdr rest) (cons name env))))
            (['.def 'Build . slots]
             (and (pure-build-slots? slots env)
                  (lp (cdr rest) env)))
            (else #f)))))
    #t #f))

;; Zero-tempfile in-memory evaluation of a single dynamic `build.ss`.
;; Preserves `(this-source-path ...)` via `module-context-path` and
;; `current-expander-path`. Returns `(values spec ffi-targets)` or `#f` on
;; unsupported shapes (triggering clean fallback).
(def (eval-isolated-build-script (path : :string))
  (let* ((norm (path-normalize path))
         (forms (call-with-input-source-file norm
                  (lambda (port)
                    (let lp ((acc '()))
                      (let ((stx (read-syntax port)))
                        (if (eof-object? stx)
                          (reverse acc)
                          (lp (cons stx acc))))))))
         (pre (get-module-prelude-context))
         (id (gensym 'yuanxu-v2-build-))
         (ctx (make-module-context id pre (symbol->string id) norm)))
    (parameterize ((current-expander-context ctx)
                   (current-expander-path (list norm))
                   (current-expander-phi 0)
                   (current-expander-marks '()))
      (let ((expanded (cons '%#begin (core-expand-module-body (cons '(export Build) forms)))))
        (slot-set! ctx 'code expanded)
        ((current-expander-eval) ((current-expander-compile) expanded))
        (let ((b (eval-syntax 'Build)))
          (and (object? b)
               (.slot? b 'defbuild-script)
               (let ((ds (.ref b 'defbuild-script)))
                 (and (object? ds)
                      (.slot? ds 'spec)
                      (let ((spec (.ref ds 'spec))
                            (ffi (and (.slot? b 'ffi-targets) (.ref b 'ffi-targets))))
                        (and (list? spec)
                             (andmap make-target? spec)
                             (values spec ffi)))))))))))
