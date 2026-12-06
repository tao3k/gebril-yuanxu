;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: built-in per-role prelude defaults and declarative per-role
;;; `role-prelude:` collection from selected Module `interface.ss` files.
;;; Invariant:
;;; - Core infrastructure (`core-spec.ss`) never statically imports any
;;;   selected Module under `modules/`.
;;; - Built-in defaults stay lean: `types`, `objects`, `func`, `syntax`,
;;;   `config`, `build` -> `module-prelude`; `interface` -> `config-prelude`.
;;; - A selected Module may explicitly declare `role-prelude: (.o role: ...)`
;;;   on its `interface.ss` to override (`':pkg/prelude`) or extend
;;;   (`'((only-in "./lib.ss" sym ...))`) a specific role's prelude.
;;; - Collection runs per role, never scans arbitrary module exports, never
;;;   constructs business scopes, rejects conflicting overrides/symbols
;;;   deterministically, excludes contributors from their own extension
;;;   (preventing self-cycles), and synthesizes at most ONE prelude file per
;;;   extended role per epoch (O(1) in total module count).

(import (runtime: :clan/poo/object)
        (only-in :std/list/list filter-map)
        (only-in :std/io/tempfile make-temporary-file-name)
        (only-in :tao3k/yuanxu/module-system/source/objects
                 yuanxu-module-source-ref? yuanxu-module-source-ref-value)
        (only-in :tao3k/yuanxu/module-system/source/observations module-source-read))
(export yuanxu-role-prelude-roles
        yuanxu-default-role-preludes
        current-yuanxu-role-preludes
        yuanxu-active-role-preludes
        yuanxu-role-prelude-for-role
        yuanxu-role-prelude-for-file
        yuanxu-file->source-role
        yuanxu-interface-text-has-role-prelude?
        yuanxu-interface-role-prelude-declarations
        yuanxu-collect-role-preludes
        yuanxu-collect-context-role-preludes
        yuanxu-selected-graph-role-preludes
        yuanxu-materialize-role-prelude!
        yuanxu-synthesized-role-prelude-path?
        yuanxu-role-prelude-metrics)

(def yuanxu-role-prelude-roles
  '(types objects func syntax config interface build))

(def yuanxu-default-role-preludes
  (.o types: ':tao3k/yuanxu/module-system/source/module-prelude
      objects: ':tao3k/yuanxu/module-system/source/module-prelude
      func: ':tao3k/yuanxu/module-system/source/module-prelude
      syntax: ':tao3k/yuanxu/module-system/source/module-prelude
      config: ':tao3k/yuanxu/module-system/source/module-prelude
      interface: ':tao3k/yuanxu/module-system/source/config-prelude
      build: ':tao3k/yuanxu/module-system/source/module-prelude
      overrides: (.o)
      extensions: (.o)
      contributor-roots: (.o)
      dir-norm-cache: (make-hash-table)
      synthesized: (make-hash-table-eq)
      metrics: (.o scanned: 0 parsed: 0 contributors: 0)))

;; Dynamic parameter holding either a collected role-preludes POO object
;; or a zero-argument thunk that lazily resolves it once per epoch.
(def current-yuanxu-role-preludes
  (make-parameter yuanxu-default-role-preludes))

(def (resolve-active-role-preludes active)
  (if (procedure? active) (active) active))

(def (yuanxu-active-role-preludes)
  (resolve-active-role-preludes (current-yuanxu-role-preludes)))

;; Private registry of Core-synthesized per-role prelude wrapper paths so
;; publication-reader admits them without opening arbitrary external paths.
(def synthesized-role-prelude-registry (make-hash-table))

(def (yuanxu-synthesized-role-prelude-path? path) => :boolean
  (if (and (string? path)
           (hash-key? synthesized-role-prelude-registry (path-normalize path)))
    #t #f))

(def (yuanxu-file->source-role (source-path : :string))
  (case (path-strip-directory source-path)
    (("types.ss") 'types)
    (("objects.ss") 'objects)
    (("func.ss") 'func)
    (("syntax.ss") 'syntax)
    (("config.ss") 'config)
    (("interface.ss") 'interface)
    (("build.ss") 'build)
    (else #f)))

;; Fast O(len) substring pre-check so modules without `role-prelude:` pay
;; zero sexp parsing and zero AST allocation.
(def (string-contains-literal? (haystack : :string) (needle : :string)) => :boolean
  (let ((n (string-length haystack))
        (m (string-length needle)))
    (if (> m n)
      #f
      (let loop ((i 0))
        (cond
         ((> (+ i m) n) #f)
         ((let inner ((j 0))
            (cond
             ((= j m) #t)
             ((char=? (string-ref haystack (+ i j)) (string-ref needle j))
              (inner (+ j 1)))
             (else #f)))
          #t)
         (else (loop (+ i 1))))))))

(def (yuanxu-interface-text-has-role-prelude? (text : :string)) => :boolean
  (string-contains-literal? text "role-prelude:"))

;; Validate one prelude library reference symbol (e.g. ':pkg/my-prelude).
(def (prelude-library-symbol? value) => :boolean
  (if (and (symbol? value)
           (let (text (symbol->string value))
             (and (> (string-length text) 1)
                  (char=? (string-ref text 0) #\:))))
    #t #f))

;; Validate one extension import clause. Only explicit `(only-in lib sym ...)`
;; clauses are admitted so collected role preludes stay minimal and conflict-checkable.
(def (extension-only-in-clause? clause) => :boolean
  (if (and (pair? clause)
           (eq? (car clause) 'only-in)
           (pair? (cdr clause))
           (pair? (cddr clause))
           (or (prelude-library-symbol? (cadr clause))
               (string? (cadr clause)))
           (andmap symbol? (cddr clause)))
    #t #f))

;; Resolve a relative library string like "./json-proto.ss" inside a module
;; whose interface compiler identity is `tao3k/yuanxu/modules/json-schema/interface`
;; to `:tao3k/yuanxu/modules/json-schema/json-proto`.
(def (resolve-module-relative-library target module-id)
  (cond
   ((prelude-library-symbol? target) target)
   ((string? target)
    (let* ((trimmed (if (string-prefix? "./" target)
                      (substring target 2 (string-length target))
                      target))
           (stem (if (string-suffix? ".ss" trimmed)
                   (substring trimmed 0 (- (string-length trimmed) 3))
                   trimmed))
           (id-str (if (symbol? module-id) (symbol->string module-id) module-id))
           (prefix (if (string-suffix? "/interface" id-str)
                     (substring id-str 0 (- (string-length id-str) (string-length "/interface")))
                     (path-strip-trailing-directory-separator (path-directory id-str)))))
      (if (and (string? prefix) (> (string-length prefix) 0) (not (string=? prefix ".")))
        (string->symbol (string-append ":" prefix "/" stem))
        target)))
   (else
    (error "invalid role-prelude library target" module-id target))))

(def (normalize-extension-clause clause module-id)
  (unless (extension-only-in-clause? clause)
    (error "role-prelude extension must be an explicit (only-in library sym ...) clause"
           module-id clause))
  (cons 'only-in
        (cons (resolve-module-relative-library (cadr clause) module-id)
              (cddr clause))))

;; Pure static datum extraction of `role-prelude:` from `interface.ss` forms.
;; Never expands or evaluates module code.
(def (extract-keyword-slot-value tail target-kw)
  (let loop ((rest tail))
    (cond
     ((or (null? rest) (null? (cdr rest))) #f)
     ((eq? (car rest) target-kw) (cadr rest))
     (else (loop (cdr rest))))))

(def (unwrap-quoted datum)
  (if (and (pair? datum) (eq? (car datum) 'quote) (pair? (cdr datum)) (null? (cddr datum)))
    (cadr datum)
    datum))

(def (datum-object->role-rows datum module-id)
  (unless (and (pair? datum) (eq? (car datum) '.o))
    (error "interface role-prelude: must be a literal (.o role: spec ...) object" module-id datum))
  (let loop ((rest (cdr datum)) (rows '()))
    (cond
     ((null? rest) (reverse rows))
     ((and (pair? (cdr rest)) (keyword? (car rest)))
      (let ((role (string->symbol (keyword->string (car rest))))
            (spec (unwrap-quoted (cadr rest))))
        (unless (memq role yuanxu-role-prelude-roles)
          (error "interface role-prelude: names an unknown source role" module-id role))
        (loop (cddr rest) (cons (cons role spec) rows))))
     (else
      (error "invalid role-prelude: slot specification in interface.ss" module-id rest)))))

(def (yuanxu-interface-role-prelude-declarations (datums : :list) module-id)
  (let loop ((forms datums))
    (cond
     ((null? forms) '())
     ((and (pair? (car forms))
           (eq? (caar forms) '.def)
           (pair? (cdar forms)))
      (let (found (extract-keyword-slot-value (cddar forms) role-prelude:))
        (if found
          (datum-object->role-rows found module-id)
          (loop (cdr forms)))))
     (else (loop (cdr forms))))))

;; Extract per-role contributions from a POO `role-prelude` object on an
;; evaluated interface publication (zero business scope evaluation).
(def (publication-role-prelude-rows publication module-id)
  (if (and (object? publication) (.slot? publication 'role-prelude))
    (let (declared (.ref publication 'role-prelude))
      (unless (object? declared)
        (error "interface role-prelude slot must be a POO object" module-id declared))
      (filter-map
       (lambda (role)
         (unless (memq role yuanxu-role-prelude-roles)
           (error "interface role-prelude declares an unknown source role" module-id role))
         (cons role (.ref declared role)))
       (.all-slots/sort declared)))
    '()))

;; Each declaration entry is either:
;;   (module-id . ((role . spec) ...))
;; or:
;;   (list module-id module-root ((role . spec) ...))
(def (unpack-declaration entry)
  (if (and (pair? entry) (pair? (cdr entry)) (string? (cadr entry)) (pair? (cddr entry)))
    (values (car entry) (cadr entry) (caddr entry))
    (values (car entry) #f (cdr entry))))

(def (safe-path-normalize path)
  (let (expanded (path-expand path))
    (with-catch (lambda (_) expanded) (lambda () (path-normalize expanded)))))

(def (normalize-dir-prefix dir)
  (string-append (path-strip-trailing-directory-separator (safe-path-normalize dir)) "/"))

;; Collect per-role prelude specifications with deterministic conflict checks:
;; - Two modules declaring different `:library` overrides for the same role -> error.
;; - Two modules extending the same role with the same exported symbol -> error.
(def (yuanxu-collect-role-preludes (declarations : :list)
                                   base: (base yuanxu-default-role-preludes)
                                   scanned: (scanned-count 0)
                                   parsed: (parsed-count 0))
  (def overrides (make-hash-table-eq))
  (def override-owners (make-hash-table-eq))
  (def extensions (make-hash-table-eq))
  (def symbol-owners (make-hash-table-eq))
  (def contributor-roots (make-hash-table-eq))
  (def contributor-count 0)
  (for-each
   (lambda (entry)
     (let-values (((module-id module-root rows) (unpack-declaration entry)))
       (when (pair? rows) (set! contributor-count (+ contributor-count 1)))
       (for-each
        (lambda (row)
          (let ((role (car row))
                (spec (cdr row)))
            (unless (memq role yuanxu-role-prelude-roles)
              (error "role-prelude contribution names an unknown source role" module-id role))
            (when module-root
              (let ((prefix (normalize-dir-prefix module-root))
                    (existing (hash-ref contributor-roots role '())))
                (unless (member prefix existing)
                  (hash-put! contributor-roots role (cons prefix existing)))))
            (cond
             ((prelude-library-symbol? spec)
              (if (hash-key? overrides role)
                (unless (eq? (hash-ref overrides role) spec)
                  (error "conflicting role-prelude overrides for source role"
                         role
                         (list (hash-ref override-owners role) (hash-ref overrides role))
                         (list module-id spec)))
                (begin
                  (hash-put! overrides role spec)
                  (hash-put! override-owners role module-id))))
             ((and (list? spec) (andmap extension-only-in-clause? spec))
              (let* ((role-syms (or (hash-get symbol-owners role)
                                   (let (t (make-hash-table-eq))
                                     (hash-put! symbol-owners role t)
                                     t)))
                    (normalized
                     (map (lambda (clause)
                            (let (norm (normalize-extension-clause clause module-id))
                              (for-each
                               (lambda (sym)
                                 (if (hash-key? role-syms sym)
                                   (let (prev (hash-ref role-syms sym))
                                     (unless (equal? prev (cons module-id (cadr norm)))
                                       (error "conflicting role-prelude symbol for source role"
                                              role sym (car prev) module-id)))
                                   (hash-put! role-syms sym (cons module-id (cadr norm)))))
                               (cddr norm))
                              (cons module-id norm)))
                          spec)))
                (hash-put! extensions role
                           (append (hash-ref extensions role '()) normalized))))
             (else
              (error "invalid role-prelude specification; expected a :library symbol or list of (only-in ...) clauses"
                     module-id role spec)))))
        rows)))
   declarations)
  (let ((role-rows
         (map (lambda (role)
                (cons role
                      (if (hash-key? overrides role)
                        (hash-ref overrides role)
                        (yuanxu-role-prelude-for-role base role))))
              yuanxu-role-prelude-roles))
        (override-obj
         (object<-alist
          (filter-map (lambda (role)
                        (and (hash-key? overrides role)
                             (cons role (hash-ref overrides role))))
                      yuanxu-role-prelude-roles)))
        (extension-obj
         (object<-alist
          (filter-map (lambda (role)
                        (let (items (hash-ref extensions role '()))
                          (and (pair? items) (cons role items))))
                      yuanxu-role-prelude-roles)))
        (roots-obj
         (object<-alist
          (filter-map (lambda (role)
                        (let (items (hash-ref contributor-roots role '()))
                          (and (pair? items) (cons role (reverse items)))))
                      yuanxu-role-prelude-roles))))
    (object<-alist
     (append role-rows
             (list (cons 'overrides override-obj)
                   (cons 'extensions extension-obj)
                   (cons 'contributor-roots roots-obj)
                   (cons 'dir-norm-cache (make-hash-table))
                   (cons 'synthesized (make-hash-table-eq))
                   (cons 'metrics (.o scanned: scanned-count
                                      parsed: parsed-count
                                      contributors: contributor-count)))))))

(def (yuanxu-role-prelude-for-role (role-preludes :~ object?) (role : :symbol))
  (unless (memq role yuanxu-role-prelude-roles)
    (error "unknown source role for role-prelude lookup" role))
  (if (.slot? role-preludes role)
    (.ref role-preludes role)
    (.ref yuanxu-default-role-preludes role)))

(def (cached-dir-prefix (role-preludes :~ object?) (dir : :string))
  (let ((cache (and (.slot? role-preludes 'dir-norm-cache) (.ref role-preludes 'dir-norm-cache))))
    (or (and cache (hash-get cache dir))
        (let* ((stripped (path-strip-trailing-directory-separator dir))
               (parent (path-directory stripped))
               (leaf (path-strip-directory stripped))
               ;; Normalize the shared parent directory once per window (e.g. /var -> /private/var)
               ;; so 10,000 sibling modules incur 1 realpath instead of 10,000.
               (prefix
                (if (and (string? parent) (> (string-length parent) 0)
                         (not (string=? parent stripped))
                         (> (string-length leaf) 0))
                  (let ((parent-norm
                         (or (and cache (hash-get cache parent))
                             (let (pn (normalize-dir-prefix parent))
                               (when cache (hash-put! cache parent pn))
                               pn))))
                    (string-append parent-norm leaf "/"))
                  (normalize-dir-prefix dir))))
          (when cache (hash-put! cache dir prefix))
          prefix))))

(def (contributor-owns-file? (role-preludes :~ object?) (role : :symbol) (source-path : :string)) => :boolean
  (if (and (.slot? role-preludes 'contributor-roots)
           (let (roots (.ref role-preludes 'contributor-roots))
             (and (object? roots) (.slot? roots role)
                  (let* ((prefixes (.ref roots role))
                         (dir (path-directory source-path))
                         (norm-dir (cached-dir-prefix role-preludes dir)))
                    (ormap (lambda (prefix) (string-prefix? prefix norm-dir)) prefixes)))))
    #t #f))

;; Materialize at most ONE temporary weak-reexport prelude file per extended role
;; per collected epoch, and cache its path in `role-preludes.synthesized`.
(def (yuanxu-materialize-role-prelude! (role-preludes :~ object?) (role : :symbol))
  (let* ((extensions (.ref role-preludes 'extensions))
         (entries (and (object? extensions) (.slot? extensions role) (.ref extensions role))))
    (if (not (and (pair? entries)))
      (yuanxu-role-prelude-for-role role-preludes role)
      (let ((cache (.ref role-preludes 'synthesized)))
        (or (hash-get cache role)
            (let* ((base-prelude (yuanxu-role-prelude-for-role role-preludes role))
                   (interface-role? (eq? role 'interface))
                   (clauses (map cdr entries))
                   (exported-syms (apply append (map cddr clauses)))
                   (dir (make-temporary-file-name
                         (string-append "yuanxu-role-prelude-" (symbol->string role) "-")))
                   (tag (symbol->string (gensym 'yuanxu-role-prelude-)))
                   (file (path-expand (string-append (symbol->string role) "-role-prelude.ss") dir)))
              (create-directory* dir)
              (call-with-output-file (list path: file truncate: #t)
                (lambda (port)
                  (display "prelude: :gerbil/core\n" port)
                  (display "package: " port) (display tag port) (newline port)
                  (display "namespace: " port) (display tag port) (display "/" port)
                  (display (symbol->string role) port) (newline port)
                  (if (eq? base-prelude ':tao3k/yuanxu/module-system/source/module-prelude)
                    (begin
                      (write `(import :gerbil/core
                                      :clan/poo/object
                                      (only-in :tao3k/yuanxu/module-system/source/module-import-syntax
                                               use-modules define-module-importer)
                                      ,@clauses
                                      (phi: +1 :gerbil/core)
                                      (phi: +2 :gerbil/core)) port)
                      (newline port)
                      (write `(export (except-out (import: :gerbil/core) object? make-object)
                                      (import: :clan/poo/object)
                                      use-modules
                                      define-module-importer
                                      ,@exported-syms
                                      (phi: +1 (import: :gerbil/core))
                                      (phi: +2 (import: :gerbil/core))
                                      (phi: 1 load-module)) port)
                      (newline port))
                    (begin
                      (write `(import ,base-prelude ,@clauses) port)
                      (newline port)
                      (write `(export (import: ,base-prelude) ,@exported-syms) port)
                      (newline port)))))
              (let (norm (path-normalize file))
                (hash-put! synthesized-role-prelude-registry norm #t)
                (hash-put! cache role norm)
                norm)))))))

(def (yuanxu-role-prelude-for-file (source-path : :string)
                                   (role-preludes (current-yuanxu-role-preludes)))
  (let (role (yuanxu-file->source-role source-path))
    (and role
         (let (resolved (resolve-active-role-preludes role-preludes))
           (if (contributor-owns-file? resolved role source-path)
             ;; Contributors compile with the base role prelude to prevent self-cycles.
             (yuanxu-role-prelude-for-role resolved role)
             (yuanxu-materialize-role-prelude! resolved role))))))

(def (read-all-datums text)
  (call-with-input-string text
    (lambda (port)
      (let loop ((forms '()))
        (let (form (read port))
          (if (eof-object? form)
            (reverse forms)
            (loop (cons form forms))))))))

;; Collect per-role preludes from a directory context's explicitly selected
;; modules using pure path projection (`selected-interface-paths`) and the
;; `"role-prelude:"` fast-path pre-check. Avoids eager `locate` (directory
;; snapshots, style-policy validation and `sources` hash registration) and
;; constructs ZERO business scopes.
(def (yuanxu-collect-context-role-preludes (context :~ object?))
  (let* ((pairs
          (cond
           ((.slot? context 'selected-interface-paths)
            (.ref context 'selected-interface-paths))
           ((and (.slot? context 'selected) (.slot? context 'locate))
            (let ((locate (.ref context 'locate)))
              (filter-map
               (lambda (id)
                 (let* ((ref (with-catch (lambda (_) #f) (lambda () (locate id))))
                        (path (and (yuanxu-module-source-ref? ref)
                                   (yuanxu-module-source-ref-value ref))))
                   (and (string? path) (cons id path))))
               (.ref context 'selected))))
           (else '())))
         (scanned 0)
         (parsed 0)
         (declarations '()))
    (for-each
     (lambda (entry)
       (let ((id (car entry))
             (path (cdr entry)))
         (set! scanned (+ scanned 1))
         (when (and (string? path) (string-suffix? "interface.ss" path))
           (let (text (with-catch (lambda (_) #f) (lambda () (module-source-read path))))
             (when (and (string? text) (yuanxu-interface-text-has-role-prelude? text))
               (set! parsed (+ parsed 1))
               (let (rows (yuanxu-interface-role-prelude-declarations
                           (read-all-datums text) id))
                 (when (pair? rows)
                   (set! declarations
                         (cons (list id (path-directory path) rows) declarations)))))))))
     pairs)
    (yuanxu-collect-role-preludes (reverse declarations)
                                  scanned: scanned
                                  parsed: parsed)))

;; Collect per-role preludes from a selected-graph's module-core publications
;; in deterministic topological module-order (constructs zero business scopes).
(def (yuanxu-selected-graph-role-preludes (selected-graph :~ object?))
  (let ((scanned 0)
        (declarations '()))
    (for-each
     (lambda (node)
       (when (eq? (.ref node 'kind) 'module-core)
         (set! scanned (+ scanned 1))
         (let* ((module-id (.ref node 'identity))
                (publication (.ref node 'publication))
                (rows (publication-role-prelude-rows publication module-id)))
           (when (pair? rows)
             (set! declarations (cons (cons module-id rows) declarations))))))
     (.ref selected-graph 'nodes))
    (yuanxu-collect-role-preludes (reverse declarations)
                                  scanned: scanned
                                  parsed: (length declarations))))

(def (yuanxu-role-prelude-metrics (role-preludes :~ object?))
  (let ((base (.ref role-preludes 'metrics))
        (synth (hash-length (.ref role-preludes 'synthesized))))
    (.o scanned: (.ref base 'scanned)
        parsed: (.ref base 'parsed)
        contributors: (.ref base 'contributors)
        synthesized: synth)))
