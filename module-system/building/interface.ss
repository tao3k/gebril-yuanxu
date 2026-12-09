;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Module System init projections. Infrastructure, not a selected module.
(import (only-in :tao3k/yuanxu/module-system/building/source-package
                 call-with-build-input-path call-with-build-source-fallbacks package-build-script-path
                 package-library-prefix register-module-build-source!)
        (only-in :tao3k/yuanxu/module-system/source/role-forms module-init-build-roots)
        (only-in :tao3k/yuanxu/module-system/source/role-preludes yuanxu-selected-graph-role-preludes)

        (only-in :tao3k/yuanxu/module-system/source/build-binding
                 current-module-ffi-build current-module-build-selection current-module-build-phase?)
        (only-in :tao3k/yuanxu/module-system/epoch/cache
                 epoch-lookup-build-spec epoch-now-seconds raw-stamps-all-current?)
        (only-in :tao3k/yuanxu/module-system/building/products
                 build-output-directory
                 current-build-source-directory call-with-selected-output-lock)
        (only-in :gerbil/expander core-import-module core-read-module/sexp
                 core-library-package-plist expander-context-id)
        (only-in :std/list/list filter-map delete-duplicates/hash)
        (runtime: :clan/poo/object)
        (only-in :clan/poo/object/slot-layout make-slot-cache)
        (only-in :clan/poo/object/slot-observation without-observation)
        (only-in :tao3k/yuanxu/module-system/source/module-binding module-binding-action)
        (only-in :tao3k/yuanxu/module-system/building/source-closure
                 call-with-build-expansion-accounting)
        (only-in :tao3k/yuanxu/module-system/source/observations
                 module-source-type module-source-name? module-source-read module-source-admit-current!
                 call-with-module-source-read-cache call-with-module-source-callback
                 current-module-source-observer
                 module-source-measure-operation))
(export yuanxu-init-build)

(def program-projector
  (module-binding-action "tao3k/yuanxu/module-system/building/program"
    'yuanxu-project-compiled-program))
(def program-cleaner
  (module-binding-action "tao3k/yuanxu/module-system/building/program"
    'yuanxu-clean-compiled-program))

;; Factories import their public binding through Gerbil. Actual artifact effects
;; retain whole runtime entry initialization. Both are inert at construction and
;; resolve every invocation without storing a procedure or admission result.
(def module-linker
  (module-binding-action "tao3k/yuanxu/module-system/interface" 'yuanxu-load-modules))
(def build-projector
  (module-binding-action "tao3k/yuanxu/module-system/building/build-projection" 'yuanxu-project-source-spec))
(def v2-build-spec-projector
  (module-binding-action "tao3k/yuanxu/module-system/graph/build-closure" 'yuanxu-v2-project-build-spec))
(def dependency-compiler
  (module-binding-action "tao3k/yuanxu/module-system/building/dependency-packages"
    'ensure-dependency-packages-compiled!))
(def current-build-clean-phase? (make-parameter #f))
;; Source discovery is demanded separately from compilation/signing.
(def test-source-projector
  (module-binding-action "tao3k/yuanxu/module-system/source/build" 'module-test-source-spec))
(def test-discovery
  (module-binding-action "tao3k/yuanxu/module-system/building/test-projection" 'module-test-projection))
(def test-layout-admitter
  (module-binding-action "tao3k/yuanxu/module-system/building/test-projection" 'admit-module-test-layout!))
(def test-file-source
  (module-binding-action "tao3k/yuanxu/module-system/building/test-projection" 'module-test-file-source))

;; Init exports inert values. Source preparation begins only on demand.
;; One init module owns one source epoch; changed input requires a fresh session.
(def (yuanxu-init-build (source : :string) declaration (program #f) (unit #f) (compiled-selection? #f))
  ;; Owned by this init projection, not a global root of the last source Graph.
  ;; Cache offsets/receiver layouts, never successful checks or unrelated cells.
  (def source-current-site (make-slot-cache 'admit-current))
  (def source-spec-site (make-slot-cache 'std-make-spec))
  (def init-file (path-expand source))
  (def root (path-directory init-file))
  (def package-build-roots (module-init-build-roots declaration))
  (def input-context-refused? #f)
  (def selection #f)
  (def fast-spec-stamps #f)
  (def compiled (and program (.o value: (program))))
  (def (test-selected-graph)
    (if compiled-selection?
      (begin
        (admit-init-declaration! (module-source-read init-file))
        (let (native (.get compiled value selected-graph))
          (.cc native admit-current:
            (lambda ()
              ;; Explicit currentness still authenticates the live source.
              (def source-graph (.get (selected!) selected-graph))
              ((.get source-graph admit-current))
              ((.get native admit-current))))))
      (.get (selected!) selected-graph)))
  (def tests (make-hash-table))
  ;; Publish guarded test inputs and native Make specifications. No
  ;; Graph acquisition, test discovery or process creation occurs here.
  (def (executable-tests source-value (owners #f) (suite #f))
    (using (source-value :~ object?)
      (def executable
      (.+ source-value
        (.o (:: tests) source: source-value
            build:
            (test-source-projector (list (lambda () (selected!)) source-value
              (path-directory init-file) init-file
              (if (.slot? source-value 'std-make-spec)
                (.get source-value std-make-spec) '())))
            std-make-spec: (test-build-spec (.get tests build))
            .for-files: file-tests
            .select: (lambda ((next-owners #f)) (test-source next-owners suite)))))
    (if suite executable
      (.o (:: @ executable)
        integration: (test-source owners 'integration)
        qualification:
        (if owners (test-source owners 'qualification)
          ;; Keep the aggregate facade inert, like the init export tests slot itself. A narrow
          ;; .select must not first discover every eligible owner's sources.
          (executable-tests
            (.o source-root: (path-directory (path-expand source))
                selected-graph: (test-selected-graph)
                spec: (.get (test-source #f 'qualification) spec)
                admit-layout: (lambda () (.get (test-source #f 'qualification) spec))
                admit-current: (lambda () (test-source #f 'qualification) (void)))
            #f 'qualification))))))
  (def (admit-init-declaration! text)
    (using (text : :string)
      (let* ((forms (call-with-input-string text read-all))
           (declared (filter (lambda (form) (and (pair? form) (eq? (car form) 'yuanxu!))) forms)))
      (unless (equal? declared (list declaration))
        (error "imported init declaration differs from its source; use a fresh source context")))))
  (def (selected!)
    (unless selection
      (admit-init-declaration! (module-source-read init-file))
      (let (init (path-expand source))
        (set! selection (module-source-measure-operation 'context
                          (lambda () (module-linker (list init)))))))
    (module-source-measure-operation 'selection-current (.get selection admit-current))
    selection)
  (def (test-current!)
    ;; A native test build can request currentness before demanding its spec.
    ;; Select here so the first request authenticates the same source context.
    (call-with-module-source-read-cache
      (lambda ()
        (selected!)
        (hash-for-each (lambda (_owners projection) ((.get projection admit-current))) tests))))
  (def (test-source (owners #f) (suite #f))
    (def view (selected!))
    (def key (list suite owners))
    (if (hash-key? tests key)
      (let (projection (hash-ref tests key))
        ;; Independent requests must still observe changed test/source inputs.
        ((.get projection admit-current))
        projection)
      (let (projection
             (executable-tests
               (.cc (call-with-module-source-callback
                      (lambda () (test-discovery (list view owners suite))))
                 'source-root (path-directory (path-expand source))) owners suite))
        ;; module-test-projection has just checked the complete snapshot. Only
        ;; inert POO composition and insertion into this private cache follow;
        ;; there is no import, caller handoff or execution requiring a recheck.
        (hash-put! tests key projection)
        projection)))
  (def (file-tests files (inputs '()) (std-make-spec '()))
    ;; The caller supplies existing package-owned runtime declarations. They
    ;; refine only demanded support targets; they never expand the test roster.
    (source-tests (.cc (call-with-module-source-callback
                         (lambda () (test-file-source (list files inputs))))
                    std-make-spec: std-make-spec)))
  (def (test-build-spec build)
    (using (build :~ object?)
      ((.get build admit-current))
    (def spec (.get build spec))
    spec))
  (def (source-tests file-source)
    ;; An explicit runtime file test does not select business Modules. Keep its
    ;; init owner current without evaluating declarations/roles; if a Graph is
    ;; later demanded, selected! adds the original complete admission boundary.
    (using (file-source :~ object?)
      (def init-input (cons init-file (module-source-read init-file)))
    (admit-init-declaration! (cdr init-input))
    (executable-tests
      (.o (:: @ file-source)
        source-root: (path-directory init-file)
        selected-graph:
        (let (view (selected!))
          (module-source-measure-operation 'selected-graph (lambda () (.get view selected-graph))))
        admit-current:
        (lambda ()
          (when selection (selected!))
          (call-with-module-source-read-cache
            (lambda ()
              (module-source-admit-current! (list init-input) "test init source changed")
              ((.get file-source admit-current)))))))))
  (def (test-spec (owners #f))
    (def projection (test-source owners))
    ;; test-source already admits this projection. A narrow request must not
    ;; traverse every previously discovered suite; explicit test-current! is
    ;; the aggregate epoch check, not a prerequisite for a single module.
    (.get projection spec))
  ;; This executable POO value shares the existing selection/projection cache.
  ;; Neither constructing it nor importing init acquires Graph or file inputs.
  (def test-source-value
    (executable-tests
      (.o source-root: (path-directory (path-expand source))
        selected-graph: (test-selected-graph)
        spec:
        (append (test-spec)
                (.get (test-source #f 'integration) spec)
                (.get (test-source #f 'qualification) spec))
        admit-layout: (lambda () (.get (test-source #f 'qualification) spec))
        admit-current: test-current!
        .select: test-source)))
  (def (refuse-input-context!)
    (set! input-context-refused? #t)
    (error "source projection changed its compiler input context; use a fresh init context"))
  (def (with-input-context (output :? :string) action)
    (using (action : :procedure)
      (when input-context-refused?
      (error "build input context was refused; use a fresh init context"))
    ;; Admit the projected source explicitly. Keep the installed libraries
    ;; ahead of source when resolving runtime bindings during preparation.
    (if (null? package-build-roots)
      (call-with-build-input-path output action refuse-input-context!)
      (call-with-build-input-path output
        (lambda ()
          (def prefix (package-library-prefix root))
          (unless prefix (error "package build roots require a Gerbil package" root))
          (register-module-build-source! root
            (string->symbol (substring prefix 0 (- (string-length prefix) 1)))
            add-load-path?: #f)
          (action))
        refuse-input-context! source-roots: (list root)))))
  (def (dependency-compile-command?) => :boolean
    (if (and (not (current-build-clean-phase?))
             (let (args (let (cmd (command-line)) (if (pair? cmd) (cdr cmd) '())))
               (not (or (equal? args '("clean")) (equal? args '("spec"))))))
      #t #f))
  (def (package-has-depends?) => :boolean
    (let (plist (with-catch (lambda (_) '())
                  (lambda () (core-library-package-plist root #t))))
      (if (and (list? plist) (pair? (pgetq depend: plist #f))) #t #f)))
  (def (ensure-dependencies! (module-ids #f) (mount-names #f) (package-roots? #t))
    (when (and (dependency-compile-command?) (package-has-depends?))
      (dependency-compiler
        (list root init-file declaration (build-output-directory) refuse-input-context!
              module-ids mount-names package-roots?))))
  ;; A consumer may add its native entry targets to the same source epoch
  ;; used by the namespace and test projections.
  (def (prepare-build (retained '()) (command #f))
    (using (retained : :list)
      (when (not command)
      (ensure-dependencies! #f #f (pair? retained)))
    (with-input-context #f
      (lambda ()
        (call-with-build-source-fallbacks (list root)
          (lambda ()
            (module-source-measure-operation 'build-projection
              (lambda ()
                (call-with-build-expansion-accounting 'module-projection
                  (lambda ()
                    (let* ((root (path-directory init-file))
                           (script (package-build-script-path root))
                           (kind (module-source-type script)))
                      (when (and kind (not (eq? kind 'regular)))
                        (error "package build script must be a regular source" script))
                      (let (build-selection
                             (if command
                               (begin
                                 (admit-init-declaration! (module-source-read init-file))
                                 (module-linker
                                   (list init-file build-selection: command)))
                               (selected!)))
                        ;; Full package build projection automatically enforces
                        ;; the yuanxu!-declared test-tree layout (cold, no eval)
                        ;; whenever the declaration opts into Yuanxu test layout
                        ;; (:test-dir, :test-independent-dirs, or require-owner-tests?:).
                        (when (and (not command)
                                   (not (current-build-clean-phase?))
                                   (let* ((ctx (.get build-selection context))
                                          (intent (.ref ctx 'intent))
                                          (wins (if (.slot? intent 'windows)
                                                  (.ref intent 'windows)
                                                  (list intent))))
                                     (ormap (lambda (w)
                                              (and (.slot? w 'test-layout-declared?)
                                                   (.ref w 'test-layout-declared?)))
                                            wins)))
                          (test-layout-admitter (list (.get build-selection context))))
                        (build-projector
                          (list build-selection
                                retained root (if kind script init-file))))))))))
          refuse-input-context!)))))
  (def (prepare-selection module-ids mount-names (package-roots? #f))
    (prepare-build (if package-roots? package-build-roots '())
      (.o modules: module-ids mounts: mount-names)))
  (def (prepare-exclusion module-ids mount-names (package-roots? #t))
    (prepare-build (if package-roots? package-build-roots '())
      (.o exclude?: #t modules: module-ids mounts: mount-names)))
  (def (compile-selection module-ids mount-names compile package-roots?: (package-roots? #f))
    ;; Make consumes the source origins admitted during projection. Keep those
    ;; origins ahead of the output library for its pre- and post-build checks.
    (using (compile : :procedure)
      (with-input-context (build-output-directory)
      (lambda ()
        (ensure-dependencies! module-ids mount-names package-roots?)
        (def build
          (parameterize
              ((current-module-ffi-build
                 (lambda (owner target)
                   (call-with-build-input-path #f
                     (lambda () (compile (list target) owner))
                     refuse-input-context! make-source: owner))))
            (prepare-selection module-ids mount-names package-roots?)))
        (.call build .with-compiler-inputs
          (lambda ()
            (def source-root (or (current-build-source-directory) root))
            (call-with-build-input-path #f
              (lambda () (compile (.get build std-make-spec) source-root))
              refuse-input-context! make-source: source-root))
          refuse-input-context!)))))
  (def (clean-build build action)
    (using ((build :~ object?) (action : :procedure))
      (.call build .with-clean-outputs
      (lambda ()
        (def source-root (or (current-build-source-directory) root))
        (call-with-build-input-path #f
          (lambda () (action source-root))
          refuse-input-context! make-source: source-root)))))
  (def (clean-selection module-ids mount-names clean package-roots?: (package-roots? #f))
    (using (clean : :procedure)
      (parameterize ((current-build-clean-phase? #t))
      (with-input-context (build-output-directory)
        (lambda ()
          (def build (prepare-selection module-ids mount-names package-roots?))
          (clean-build build
            (lambda (source-root) (clean (.get build std-make-spec) source-root))))))))
  ;; Reuse the Make selection and its admitted leaf scopes.
  (def (selected-link-entries)
    (call-with-build-source-fallbacks (list (path-directory init-file))
      (lambda ()
        (filter-map
          (lambda (record)
            (let (scope (.get record scope))
              (and (.slot? scope 'program-entry)
                   (let (entry (.get scope program-entry))
                     (let-values (((_prelude owner _namespace _body)
                                   (core-read-module/sexp (.get record source value))))
                       (unless (and (symbol? entry)
                                    (equal? (path-directory (symbol->string owner))
                                            (path-directory (symbol->string entry))))
                         (error "program entry is outside its selected module" (.get record identity) entry))
                       (cons entry scope))))))
          (.get (selected!) selected-records)))))
  (def (selected-link-targets library)
    (using (library : :string)
      (def package (path-strip-trailing-directory-separator (path-directory library)))
    (def prefix (if (string=? package "") "" (string-append package "/")))
    (def package-parts (if (string=? package "") '() (string-split package #\/)))
    (def targets
      (map (lambda (selected)
             (def entry-value (car selected))
             (def scope (cdr selected))
             ;; A leaf can name the extra runtime metadata that it will load
             ;; by name. Its compiled entry always provides ordinary imports.
             (def runtime-imports
               (if (.slot? scope 'program-runtime-imports)
                 (.get scope program-runtime-imports)
                 (list (string->symbol (string-append ":" library)))))
             (unless (and (list? runtime-imports)
                          (andmap (lambda (name)
                                    (and (symbol? name)
                                         (string-prefix? ":" (symbol->string name))))
                                  runtime-imports))
               (error "expected program runtime library imports" entry-value runtime-imports))
             (let (directory (path-strip-trailing-directory-separator
                               (path-directory (symbol->string entry-value))))
               (unless (and (string-prefix? prefix directory)
                            (> (string-length directory) (string-length prefix)))
                 (error "selected program entry is outside its package directory" entry-value))
               (let (parts (append package-parts '("programs")
                             (string-split (substring directory (string-length prefix)
                                             (string-length directory)) #\/)))
                 (unless (andmap module-source-name? parts)
                   (error "invalid selected program output path" entry-value))
                 (.o entry: entry-value imports: runtime-imports destination: parts))))
           (selected-link-entries)))
    (def names (map (lambda (target) (.get target destination)) targets))
    (unless (= (length names) (length (delete-duplicates/hash names)))
      (error "selected modules share a link output name" names))
    targets))
  (def (link-destination output parts)
    (using ((output : :string) (parts : :list))
      (foldl (lambda (part parent)
             (let* ((path (path-expand part parent))
                    (kind (module-source-type path)))
               (when (and kind (not (eq? kind 'directory)))
                 (error "expected an ordinary selected program output directory" path))
               path))
           output parts)))
  (def (with-link options build)
    (using ((options : :procedure) (build : :procedure))
      (lambda args
      (def (run-build)
        ;; Make prepends the source directory. Resolve installed products
        ;; on the original load path when projecting executable metadata.
        (let (inputs (load-path))
          (dynamic-wind void (lambda () (apply build args))
            (lambda () (set-load-path! inputs)))))
      (def (with-targets prepare action (clean? #f))
        ;; Admit the same source owners before native Make changes its .ssi files.
        (using ((prepare : :procedure) (action : :procedure))
          (def library (symbol->string (expander-context-id (core-import-module init-file))))
        ;; Linking can demand selection before Make constructs its spec.
        ;; Resolve declared build roots and package-local sources in the same
        ;; input context, matching build-spec on cold builds.
        (defvalues (selection targets)
          (with-input-context #f
            (lambda ()
              (call-with-build-source-fallbacks (list root)
                (lambda ()
                  (values (.get (selected!) selected-graph) (selected-link-targets library)))
                refuse-input-context!))))
        (def output (build-output-directory))
        (def (finish flags)
          (for-each (lambda (target)
                      (action target (link-destination output (.get target destination)) flags))
                    targets))
        (parameterize ((current-module-build-selection selection))
          (if clean?
            (with-input-context output
              (lambda ()
                (clean-build (.get exports build)
                  (lambda (_source-root)
                    (run-build)
                    (finish (prepare))))))
            (begin
              (run-build)
              (let (flags (prepare))
                (unless (null? targets)
                  (call-with-selected-output-lock output
                    (lambda () (finish flags))))))))))
      (match args
        ((or [] ["compile" . _])
         (ensure-dependencies! #f #f #t)
         (with-targets options
           (lambda (target destination flags)
             (create-directory* destination)
             (program-projector
               (list (.get target entry) destination (.get target imports)
                 gsc-options: flags)))))
        (["clean"]
         (parameterize ((current-build-clean-phase? #t))
           (with-targets void (lambda (_target destination _flags)
                                (program-cleaner (list destination))) #t)))
        (["spec"]
         (parameterize ((current-build-clean-phase? #t))
           (run-build)))
        (else (run-build))))))
  ;; The generated read-only identifier calls this accessor, as the existing
  ;; Build role binding does. Reflection receives the actual namespace object.
  (def (build-spec build)
    (using (build :~ object?)
      (with-input-context #f
      (lambda ()
        ;; defbuild-script reads the spec before std/make adds srcdir.
        ;; Both collecting and preparing it can resolve local imports.
        (call-with-build-source-fallbacks (list root)
          (lambda ()
            (def spec (.ref/inline build source-spec-site))
            (.call build .admit-spec spec)
            (.call build .prepare-compiler-contexts)
            spec)
          refuse-input-context!)))))
  (def (fast-build-spec (module-ids #f) (mount-names #f) (package-roots? #f) (exclude? #f) (record-stamps? #f))
    (def retained (if package-roots? package-build-roots '()))
    (def has-command? (or module-ids mount-names exclude?))
    (def command
      (and has-command?
           (if exclude?
             (.o exclude?: #t modules: (or module-ids '()) mounts: (or mount-names '()))
             (.o modules: (or module-ids '()) mounts: (or mount-names '())))))
    (def command-datum
      (and has-command?
           (list (if exclude? 'exclude 'include) (or module-ids '()) (or mount-names '()))))
    (def (fallback!)
      (build-spec (prepare-build retained command)))
    (if (or input-context-refused?
            compiled-selection?
            (current-module-source-observer)
            (current-module-build-phase?)
            (current-module-ffi-build))
      (fallback!)
      (begin
        (when (not has-command?)
          (ensure-dependencies! #f #f (pair? retained)))
        (let* ((init-norm (path-normalize init-file))
               (hit (module-source-measure-operation 'epoch-spec-lookup
                      (lambda ()
                        (epoch-lookup-build-spec init-norm declaration command-datum retained)))))
          (if hit
            (begin
              (when record-stamps? (set! fast-spec-stamps (.ref hit 'stamps)))
              (.ref hit 'spec))
            (let ((projected
                   (with-input-context #f
                     (lambda ()
                       (call-with-build-source-fallbacks (list root)
                         (lambda ()
                           (module-source-measure-operation 'v2-build-spec-project
                             (lambda ()
                               (v2-build-spec-projector
                                 (list init-norm declaration command retained command-datum)))))
                         refuse-input-context!)))))
              (if projected
                (begin
                  (when record-stamps? (set! fast-spec-stamps (.ref projected 'stamps)))
                  (.ref projected 'spec))
                (fallback!))))))))
  (def window-hidden-slots '(__std-make-spec no-applicable-method .fallback-handler))
  (def window-build-protocol
    (.o fallback-slot-present?:
        (lambda (self slot)
          (and (not (memq slot window-hidden-slots))
               (.slot? (.ref self '.fallback-handler) slot)))
        fallback-slot-names:
        (lambda (self names)
          (filter (lambda (slot) (not (memq slot window-hidden-slots)))
            (append names
                    (filter (lambda (slot) (not (memq slot names)))
                            (.all-slots (.ref self '.fallback-handler))))))))
  (def (window-mount-root-path mount)
    ;; Extract the declared directory string for `mount` directly from `declaration`
    ;; without loading the linker, so demanding a mounted window with a missing
    ;; source directory fails immediately with no-such-file-or-directory.
    (let lp ((rest (if (pair? declaration) (cdr declaration) '())))
      (cond
       ((null? rest) #f)
       ((and (eq? (car rest) ':load-modules) (pair? (cdr rest)) (string? (cadr rest)))
        (let ((dir (cadr rest)))
          (let scan ((tail (cddr rest)))
            (cond
             ((or (null? tail) (eq? (car tail) ':load-modules)) (lp tail))
             ((and (eq? (car tail) 'mount:) (pair? (cdr tail)))
              (if (eq? (cadr tail) mount)
                (path-expand dir root)
                (lp (cddr tail))))
             (else (scan (cdr tail)))))))
       (else (lp (cdr rest))))))
  (def (window-namespace mount)
    ;; Namespace reads retain the mounted directory's ordinary admission and
    ;; reflection lazily via POO `fallback-to`, so demanding `__std-make-spec`
    ;; never forces eager runtime module linking of unrelated windows.
    (using (mount : :symbol)
      (unless compiled
        (let ((mroot (window-mount-root-path mount)))
          (when mroot (file-info mroot #t))))
      (make-object
        supers: (list (fallback-to (lambda () (.ref (module-namespace) mount))
                                   reserved: '(__std-make-spec)))
        protocol: window-build-protocol
        slots:
        (list (cons '__std-make-spec
                ($thunk-slot-spec
                  (lambda ()
                    (without-observation
                      (lambda ()
                        (fast-build-spec '() (list mount) #f #f #f))))))))))
  (def (module-namespace (mount #f))
    (cond
      (mount (window-namespace mount))
      ;; Dynamic Gerbil objects use generation-local Gambit units. The compiled
      ;; program value already identifies native lowering; a static unit-name
      ;; probe must not send a dynamic namespace back to the source reader.
      (compiled (if compiled-selection? (.get compiled value modules) (.get compiled value)))
      ((and unit (##lookup-registered-module unit))
       (error "init has no compiled Module publication" unit))
      (else (.get (selected!) modules))))
  (def (active-selection!)
    (if compiled-selection?
      (.get compiled value)
      (selected!)))
  (def exports
    (.o (:: self)
        build: (prepare-build package-build-roots)
        std-make-spec:
        (without-observation
          (lambda ()
            (if (.ref/cached self 'build (lambda () #f))
              (build-spec (.ref self 'build))
              (fast-build-spec #f #f #t #f #t))))
        role-preludes: (yuanxu-selected-graph-role-preludes (.get (selected!) selected-graph))
        .make-spec-for:
        (lambda ((module-ids '()) mounts: (mount-names '()) package-roots?: (package-roots? #f))
          (without-observation
            (lambda ()
              (fast-build-spec module-ids mount-names package-roots? #f #f))))
        .make-spec-without:
        (lambda ((module-ids '()) mounts: (mount-names '()) package-roots?: (package-roots? #t))
          (without-observation
            (lambda ()
              (fast-build-spec module-ids mount-names package-roots? #t #f))))
        .with-link: with-link
        .compile-selection: compile-selection
        .clean-selection: clean-selection
        admit-current:
        (lambda ()
          (when (and fast-spec-stamps
                     (not (.ref/cached self 'build (lambda () #f)))
                     (not (raw-stamps-all-current? fast-spec-stamps (epoch-now-seconds))))
            (error "stale selected build input; regenerate the build entry"))
          (with-input-context #f
            (lambda () ((.ref/inline build source-current-site)))))
        activation-receipts: (.get (active-selection!) activation-receipts)
        convergence: (.get (active-selection!) convergence)
        .converge-profiles:
        (lambda args
          (apply (.get (active-selection!) .converge-profiles) args))
        .apply-runtime-overlay:
        (lambda (assembly-result runtime-slot-updates)
          ((.get (active-selection!) .apply-runtime-overlay) assembly-result runtime-slot-updates))
        tests: test-source-value))
  (values exports module-namespace))
