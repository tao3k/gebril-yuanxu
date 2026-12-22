;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Project selected sources to ordinary std/build-script specifications.
;;; std/make owns compilation, dependency scheduling and clean.
(import (only-in :std/string/path path-absolute?)
        (only-in :tao3k/yuanxu/module-system/building/source-package
                 package-prelude-identity call-with-build-source-fallbacks)
        (only-in :tao3k/yuanxu/module-system/building/program-publication project-program-init)
        (only-in :gerbil/expander core-import-module core-resolve-library-module-path
                 expander-context-id module-context? module-context-path import-module current-expander-compiling?)
        (only-in :tao3k/yuanxu/module-system/building/source-closure
                 for-each-build-module call-with-build-stage
                 package-static-library-closure call-with-source-closure-registry)
        (only-in :tao3k/yuanxu/module-system/building/products build-output-directory
                 current-build-source-directory call-with-selected-output-lock
                 selected-output-source-directory artifact-files)
        (only-in :tao3k/yuanxu/module-system/source/deferred-declaration module-entry-action)
        (only-in :tao3k/yuanxu/module-system/source/build-binding
                 current-module-build-phase? current-module-build-selection)
        (runtime: :clan/poo/object)
        (only-in :clan/poo/object/slot-layout make-slot-cache)
        (only-in :tao3k/yuanxu/module-system/interface yuanxu-load-modules)
        (only-in :tao3k/yuanxu/module-system/source/build unique-build-inputs module-test-source-spec retained-build-entries BuildSpecContract)
        (only-in :tao3k/yuanxu/module-system/building/program-products resolve-make-target-inputs)
        (only-in :tao3k/yuanxu/module-system/source/static-inputs module-static-compiler-inputs)
        (only-in :clan/poo/type validate)
        (only-in :tao3k/yuanxu/module-system/source/preparation build-target-name yuanxu-prepare-module-retained-source yuanxu-prepare-module-build-source
                 call-with-module-compiler-inputs call-with-module-compiler-input-bindings)
        (only-in :tao3k/yuanxu/module-system/source/admission module-source-type
                 module-source-name? module-source-admit-current! call-with-module-source-read-cache
                 module-source-measure-operation))
(export yuanxu-project-source-spec)
(def issue-build-artifacts
  (module-entry-action 'tao3k/yuanxu/module-system/building/build-projection
    "tao3k/yuanxu/module-system/building/artifacts"
    'tao3k/yuanxu/module-system/building/artifacts#call-with-build-artifact-issuance))
(def with-static-compiler-inputs
  (module-entry-action 'tao3k/yuanxu/module-system/building/build-projection
    "tao3k/yuanxu/module-system/building/artifacts"
    'tao3k/yuanxu/module-system/building/artifacts#call-with-static-compiler-inputs))

(def process-build-artifacts
  (module-entry-action 'tao3k/yuanxu/module-system/building/build-projection
    "tao3k/yuanxu/module-system/building/artifacts"
    'tao3k/yuanxu/module-system/building/artifacts#run-build-artifact-process))
(def project-compiled-program
  (module-entry-action 'tao3k/yuanxu/module-system/building/build-projection
    "tao3k/yuanxu/module-system/building/program"
    'tao3k/yuanxu/module-system/building/program#yuanxu-project-compiled-program))
(def (collect-build-entries selected kept retained library-source?)
  (using ((selected : :list) (kept : :list) (retained : :list) (library-source? : :procedure))
    (def sources (make-hash-table-eq))
  (def libraries-seen (make-hash-table-eq))
  (def (first? entry (selected? #f))
    (using (entry :~ object?)
      (def id (.ref entry 'compiler-identity))
    (cond
     ((hash-get sources id)
      => (lambda (old)
           (unless (and (equal? (.ref old 'path) (.ref entry 'path))
                        (equal? (.ref (.ref old 'input) 'compiler-forms)
                                (.ref (.ref entry 'input) 'compiler-forms)))
             (error "conflicting compiler inputs" id))))
     (else (hash-put! sources id entry)))
    ;; Compiler identity authenticates source, not product or compiler options.
    ;; EXE options belong to its binary; a library retains its own options.
    (if (or (and (.slot? entry 'make-kind) (eq? (.ref entry 'make-kind) exe:))
            (and selected? (not (library-source? entry))))
      #t
      (let (old (hash-get libraries-seen id))
        (if old
          (begin
            (unless (equal? (.ref old 'options) (.ref entry 'options))
              (error "conflicting compiler inputs" id))
            #f)
          (begin
            (hash-put! libraries-seen id entry)
            #t))))))
  (def modules (filter (lambda (entry) (first? entry #t)) selected))
  (def libraries
    (filter-map
      (lambda (entry target) (and (first? entry) (cons entry target)))
      kept retained))
  (values modules libraries)))

(def (yuanxu-project-source-spec source retained root entry-source demand: (demand #f))
  (if demand
    (module-test-source-spec source demand root entry-source retained)
    (project-selected-source-spec source retained root entry-source)))

(def (project-selected-source-spec source retained root entry-source)
  (when (current-module-build-phase?)
    (error "Module build phase cannot recursively project the root specification"))
  (unless (and (string? root) (path-absolute? root)
               (string? entry-source) (path-absolute? entry-source))
    (error "build projection requires absolute source and entry roots"))
  (def view (if (string? source) (yuanxu-load-modules source) source))
  (def context (and (.slot? view 'context) (.ref view 'context)))
  (def roots (and context (.slot? context 'imported-source-roots) (.ref context 'imported-source-roots)))
  ;; Retained libraries may reach a selected dependency before it has .ssi
  ;; files. Their native expansion uses the same admitted source roots.
  (def (with-source-roots action)
    (using (action : :procedure)
      (if roots (call-with-build-source-fallbacks roots action) (action))))
  (with-source-roots
    (lambda ()
      (parameterize ((current-module-build-selection
                       (and (.slot? view 'selected-graph) (.ref view 'selected-graph))))
        (project-build-view view retained root entry-source with-source-roots (if roots #t #f))))))

(def (project-build-view view retained root entry-source with-source-roots imported-sources?)
  (using ((view :~ object?) (root : :string) (entry-source : :string) (with-source-roots : :procedure) (imported-sources? : :boolean))
    (def entry-input
    (module-source-measure-operation 'build-entry-header
      (lambda () (yuanxu-prepare-module-build-source entry-source void))))
  (def package-prefix
    (path-strip-trailing-directory-separator
      (path-directory (symbol->string (.ref entry-input 'compiler-identity)))))
  (def identity-prefix (string-append package-prefix "/"))
  (def language (package-prelude-identity root))
  ;; A separately named language needs this ownership check. The ordinary
  ;; package prelude is already part of the package's retained libraries.
  (def owned-prelude
    (and language (not (string-prefix? identity-prefix (symbol->string language)))
         (path-normalize (path-expand "prelude.ss" root))))
  (def (package-prelude-entry? entry)
    (using (entry :~ object?)
      (if (and owned-prelude (equal? (.ref entry 'path) owned-prelude)
             (eq? (.ref entry 'compiler-identity) language))
      #t #f)))
  (def (local-entry? entry)
    (using (entry :~ object?)
      (if (or (package-prelude-entry? entry)
            (string-prefix? identity-prefix
                            (symbol->string (.ref entry 'compiler-identity))))
      #t #f)))
  (let* ((graph (module-source-measure-operation 'build-selected-graph
                  (lambda ()
                    (call-with-build-stage 'build-selected-graph
                      (lambda () (.ref view 'build-graph))))))
         (graph-entries (.ref graph 'entries))
         (module-roots
          (map (lambda (entry)
                 (path-directory (.ref entry 'path)))
               (filter (lambda (entry) (eq? (.ref entry 'kind) 'publication)) graph-entries)))
         (init-source
          (and (.slot? view 'context) (.ref (.ref view 'context) 'init-source)))
         (installed-libraries (make-hash-table-eq))
         (installed-library?
          (lambda (entry)
            (def id (.ref entry 'compiler-identity))
            (def name (string->symbol (string-append ":" (symbol->string id))))
            (def resolved
              (with-catch (lambda (failure) (if (syntax-error? failure) #f (raise failure)))
                (lambda () (core-resolve-library-module-path name))))
            (and (string? resolved) (string=? (path-extension resolved) ".ssi")
                 (begin (hash-put! installed-libraries id #t) #t))))
         (make-target-index
          (and (.slot? graph 'std-make-targets)
            (let (index (make-hash-table))
              (for-each
                (lambda (row)
                  (hash-put! index (car row) (cons (cdr row) (hash-ref index (car row) '()))))
                (.ref graph 'std-make-targets))
              index)))
         (module-source?
          (lambda (entry)
            (def path (.ref entry 'path))
            (or (null? module-roots) (equal? path init-source)
                (package-prelude-entry? entry)
                ;; A reached public library is a product when the selected
                ;; Graph's native import closure already declares its target.
                ;; Root facades may live outside individual Module directories.
                (and make-target-index (hash-key? make-target-index path))
                (ormap (lambda (directory) (string-prefix? directory path)) module-roots)
                ;; Selected Module roots above retain their source products.
                ;; Other foreign libraries remain prerequisites even when pkg
                ;; dependencies share this consumer's Gerbil output directory.
                (and (not (local-entry? entry)) (not (installed-library? entry))))))
         ;; Native imports and the retained package closure own the targets.
         ;; Lower a reached yuanxu! declaration below; do not manufacture a
         ;; target merely because this selection was obtained from init.
         (retained-states (make-hash-table-eq))
         ;; Preparing retained headers only observes source and package metadata.
         ;; Share the existing pure read window across their own source guards.
         ;; The projection owns selected-Graph admission once per boundary; end
         ;; this window before compilation or independent currentness checks.
         (capture-retained
          (lambda (value checker path ready? state)
            (when state
              (hash-put! retained-states (.ref value 'compiler-identity)
                (lambda (input actual)
                  (and (eq? input value) (eq? actual checker) (state)))))
            value))
         (retained-inputs '())
         (retained-contexts '())
         (kept (module-source-measure-operation 'build-retained-entries
                 (lambda ()
                   (call-with-module-source-read-cache
                     (lambda ()
                       (retained-build-entries retained root package-prefix graph-entries
                         programs?: #t capture: capture-retained))))))
         ;; Discover native import closure statically (O(V+E), zero full-body
         ;; macro expansion unless an entry invokes a risky import macro).
         (additional-spec
          (if (null? retained)
            '()
            (let* ((names (map (lambda (target) (if (string? target) target (cadr target))) retained))
                   (program? (ormap (lambda (row) (and (pair? row) (eq? (car row) exe:))) retained))
                   (pkg-sym (string->symbol package-prefix))
                   (ext-roots (and program? (make-hash-table-eq))))
              (def (resolve-local-package identity)
                (let ((name (and (symbol? identity) (symbol->string identity))))
                  (and name
                       (or (eq? identity language) (string-prefix? identity-prefix name))
                       (let* ((rel (if (eq? identity language) "prelude"
                                     (substring name (string-length identity-prefix) (string-length name))))
                              (p (path-normalize (path-expand (string-append rel ".ss") root))))
                         (and (file-exists? p) (cons p #t))))))
              (def closure
                (call-with-build-source-fallbacks (list root)
                  (lambda ()
                    (call-with-source-closure-registry
                      (lambda () (and program? #t))
                      (lambda ()
                        (let ((res
                                (package-static-library-closure root pkg-sym
                                  (map (lambda (name) (string-append name ".ss")) names)
                                  resolve-local-package
                                  (lambda (_id _path _pay) (void))
                                  on-external!: (if ext-roots
                                                  (lambda (mod-sym) (hash-put! ext-roots mod-sym #t))
                                                  void))))
                          (when ext-roots
                            (let ((ext-seen (make-hash-table-eq)))
                              (hash-for-each
                                (lambda (mod-sym _present)
                                  (let ((ctx (with-catch (lambda (_) #f)
                                               (lambda () (core-import-module mod-sym)))))
                                    (when (module-context? ctx)
                                      (for-each-build-module ctx
                                        (lambda (dependency)
                                          (set! retained-contexts (cons dependency retained-contexts)))
                                        ext-seen))))
                                ext-roots)))
                          res))))))
              (filter
                (lambda (name)
                  (and (not (member name names))
                       ;; An inferred library row carries no options of its own.
                       ;; Preserve explicit options on a target the Module owns.
                       (not (and make-target-index
                                 (ormap (lambda (target)
                                          (or (string? target) (eq? (car target) gxc:)))
                                   (hash-ref make-target-index
                                     (path-expand (string-append name ".ss") root) '()))))))
                closure))))
         (retained
          (append additional-spec
            (map (lambda (target)
                   (resolve-make-target-inputs target root
                     (lambda (input) (set! retained-inputs (cons input retained-inputs)))))
                 retained)))
         (kept
          (append
            (retained-build-entries additional-spec root package-prefix graph-entries
              programs?: #t capture: capture-retained)
            kept))
         (kept (map (lambda (entry)
                      (if (and init-source (equal? (.ref entry 'path) init-source))
                        (project-program-init view graph entry) entry))
                    kept))
         ;; A declared package library may itself reach init. Project that
         ;; same native owner once, regardless of which edge discovered it.
         (graph-entries (map (lambda (entry)
                               (if (and init-source (equal? (.ref entry 'path) init-source))
                                 (project-program-init view graph entry) entry))
                             graph-entries))
         (selected-entries (filter module-source? graph-entries))
         ((values module-entries library-entries)
          (collect-build-entries selected-entries kept retained
            (lambda (entry)
              (or (not make-target-index)
                  (ormap (lambda (target) (or (string? target) (eq? (car target) gxc:)))
                         (hash-ref make-target-index (.ref entry 'path) '()))))))
         (target-entries (append module-entries (map car library-entries)))
         (entries
           (let (seen (make-hash-table-eq))
             (filter (lambda (entry)
                       (def id (.ref entry 'compiler-identity))
                       (and (not (hash-key? seen id))
                            (begin (hash-put! seen id #t) #t))) target-entries)))
         (compiler-input-entries
          (let (seen (make-hash-table-eq))
            (filter (lambda (entry)
                      (def id (.ref entry 'compiler-identity))
                      (and (not (hash-key? seen id))
                           ;; The graph still observes the prerequisite's
                           ;; original source. Leave its native binding intact.
                           (not (hash-key? installed-libraries id))
                           (begin (hash-put! seen id #t) #t)))
                    (append graph-entries kept))))
         (compiled-init-entries
          (filter (lambda (entry) (eq? (.ref entry 'kind) 'init-publication)) entries))
         (foreign? (ormap (lambda (entry) (not (local-entry? entry))) entries))
         (observed (unique-build-inputs
                     (append (.ref entry-input 'source-inputs) (.ref graph 'compiler-inputs)
                       retained-inputs
                       (foldr append '()
                         (map (lambda (entry) (.ref (.ref entry 'input) 'source-inputs)) kept)))))
         (module-value
          (foldr append '() (map (lambda (entry)
                 (let* ((name (if foreign?
                                (symbol->string (.ref entry 'compiler-identity))
                                (build-target-name (.ref entry 'compiler-identity) package-prefix language)))
                        (expected (path-expand (string-append name ".ss") root)))
                   ;; A multi-package projection uses native compiler identities
                   ;; in its owned prefix-free source view. Absolute author paths
                   ;; cannot predict native Make output locations correctly.
                   (unless (or foreign?
                               (equal? (path-normalize expected) (path-normalize (.ref entry 'path))))
                     (error "source target does not match repository path" name (.ref entry 'path)))
                   (if make-target-index
                     (map
                       (lambda (row)
                         (def target row)
                         (if (string? target) name
                           `(,(car target) ,name ,@(cddr target))))
                       (reverse (hash-ref make-target-index (.ref entry 'path) '())))
                     (list `(gxc: ,name ,@(.ref entry 'options)))))) module-entries)))
         ;; Keep the package's original native targets/options. The only
         ;; overlap removal is an already checked identical selected target.
         (library-value
           (map (lambda (row)
                  (let (entry (car row))
                    (if foreign?
                      (let (target (cdr row))
                        `(,(if (pair? target) (car target) gxc:)
                          ,(symbol->string (.ref entry 'compiler-identity))
                          ,@(if (pair? target) (cddr target) (.ref entry 'options))))
                      (cdr row))))
                library-entries))
         (build-value (append module-value library-value)))
    (unless (null? (.ref graph 'other-projections))
      (error "direct source projection requires a dedicated consumer for generated contributions"))
    (def (compiler-source-state)
      ;; Native target rows and their source guards do not need the compiler's
      ;; input routing index. Capture selected routing only for compilation,
      ;; with the original input/checker identities and before the fresh guard.
      (module-source-measure-operation 'compiler-source-state
        (lambda ()
          (def selected-states (make-hash-table-eq))
          (for-each
            (lambda (entry)
              (when (eq? (.ref entry 'kind) 'source)
                (let* ((input (.ref entry 'input))
                       (state ((.ref graph '.source-input-state) input))
                       (checker (.ref input 'admit-current)))
                  (when state
                    (hash-put! selected-states (.ref entry 'compiler-identity)
                      (lambda (value actual)
                        (and (eq? value input) (eq? checker actual) (state))))))))
            graph-entries)
          (lambda (input actual identity)
            (let (state (or (hash-get retained-states identity)
                            (hash-get selected-states identity)))
              (and state (state input actual)))))))
    (def (current!)
      (with-source-roots
        (lambda ()
          (module-source-measure-operation 'build-current
            (lambda ()
              (call-with-module-source-read-cache
                (lambda ()
                  ((.ref graph 'compiler-current))
                  (for-each (lambda (entry) ((.ref (.ref entry 'input) 'admit-current))) kept)
                  (module-source-admit-current! observed))))))))
    (def (publication-current!)
      (current!)
      ;; Output issuance covers the entire selected Graph. Ordinary selected
      ;; compilation does not yet implement the cross-owner issuance obligations.
      (when foreign?
        (error "selected Graph publication requires all package owners")))
    (def (require-spec-identity! value)
      (unless (eq? value build-value)
        (error "build specification differs from the init-owned Make targets")))
    (def (admit-spec value)
      ;; Every use checks the actual native value against this init's two
      ;; independently produced inputs. This is not a cached admission verdict.
      (require-spec-identity! value)
      (validate BuildSpecContract
        (.o module-spec: module-value retained-spec: library-value spec: value))
      value)
    (def spec-site (make-slot-cache 'std-make-spec))
    (def (with-admitted-spec receiver action (check-outputs! current!))
      (using ((receiver :~ object?) (action : :procedure) (check-outputs! : :procedure))
        (parameterize ((current-module-build-selection (.ref graph 'selected-graph)))
        (current!)
        (admit-spec (.ref/inline receiver spec-site))
        (begin0 (action)
          (check-outputs!)
          (admit-spec (.ref/inline receiver spec-site))))))
    (def (check-output-sources!)
      (if imported-sources?
        ;; Make can replace resolution from an authored .ss with its new .ssi.
        ;; Recheck the same authenticated sources of this Make spec, while the
        ;; graph still checks prerequisites and the original input snapshots.
        (call-with-module-compiler-input-bindings entries current! source-owner: graph)
        (current!)))
    ;; Capture once from the very import contexts that selected the native
    ;; targets. The guard on each captured input still runs for every link.
    (def identities (map (cut .ref <> 'compiler-identity) entries))
    (def captured-static
      (module-static-compiler-inputs
        (append (if (.slot? graph 'link-contexts) (.ref graph 'link-contexts) '())
                (reverse retained-contexts))
        identities))
    (def with-compiler-inputs
        (lambda (receiver action (refuse-input-context #f) (record-selected-view? #f))
          ;; Reject derived specs before a graph's state callback can run.
          (require-spec-identity! (.ref receiver 'std-make-spec))
          (def source-state (compiler-source-state))
          (def (compile-inputs)
            (with-admitted-spec receiver
              (lambda ()
                (def (run-inputs)
                  (call-with-module-compiler-inputs compiler-input-entries action unified?: foreign?
                        recorded-entries:
                        (append
                          (filter (lambda (entry) (eq? (.ref entry 'kind) 'init-publication)) entries)
                          (if (and record-selected-view? (not foreign?) (equal? package-prefix "tao3k/yuanxu"))
                            module-entries '()))
                        source-reads: (.ref graph '.with-compiler-source-reads)
                        source-import: (.ref graph '.with-compiler-source-import)
                        source-state: source-state source-owner: graph
                        refuse-input-context: refuse-input-context))
                (if foreign?
                  ;; Evict transient staged .yuanxu-source/*.ss contexts when
                  ;; exiting a unified foreign build so a subsequent projection
                  ;; in the same process never resolves a staged mirror instead
                  ;; of the declared package source.
                  (call-with-source-closure-registry (lambda () #f) run-inputs)
                  (run-inputs)))
              check-output-sources!))
          (with-source-roots
            (lambda ()
              (if foreign? (compile-inputs)
                (call-with-selected-output-lock (build-output-directory) compile-inputs))))))
    (call-with-build-stage 'projection-current current!)
    (.o (:: projection) selected-graph: (.ref graph 'selected-graph) build-graph: graph
        compiler-identities: identities
        ;; Sources outside the selected Module roots remain observed compiler
        ;; dependencies; ordinary Core libraries have their own package list.
        dependency-identities:
        (filter (lambda (id) (not (memq id (.ref projection 'compiler-identities))))
          (map (cut .ref <> 'compiler-identity) compiler-input-entries))
        source-inputs: observed
        static-inputs: captured-static
        .with-static-inputs:
        (lambda (action) (with-static-compiler-inputs (list projection action)))
        .admit-spec: admit-spec
        .prepare-compiler-contexts:
        (lambda ()
          (require-spec-identity! (.ref projection 'std-make-spec))
          (if (null? compiled-init-entries)
            (current!)
            (with-admitted-spec projection
              (lambda ()
                (call-with-module-compiler-input-bindings compiler-input-entries
                  (lambda ()
                    ;; Reload in Gerbil's actual dependency order. Reloading
                    ;; only init leaves cached consumers pointing at its OLD
                    ;; context, so native linking misses the generated imports.
                    (def owned (make-hash-table))
                    (def seen (make-hash-table-eq))
                    (def paths '())
                    (for-each (lambda (entry) (hash-put! owned (.ref entry 'path) #t)) entries)
                    (for-each
                      (lambda (entry)
                        (for-each-build-module (core-import-module (.ref entry 'path))
                          (lambda (context)
                            (def path (module-context-path context))
                            (when (and (string? path) (hash-get owned path))
                              (hash-remove! owned path)
                              (set! paths (cons path paths)))) seen)) entries)
                    (parameterize ((current-expander-compiling? #t))
                      (for-each (lambda (path) (import-module path #t #f))
                        (reverse paths))))
                  source-owner: graph)))))
        ;; Ordinary package Make and issued compilation share role lowering,
        ;; not authority. A package build does not mint publication approval.
        .with-compiler-inputs:
        (lambda (action (refuse #f) (record-view? #f))
          (with-compiler-inputs projection action refuse record-view?))
        .project-program:
        (lambda (entry directory (options '()))
          (unless (and (symbol? entry) (memq entry identities))
            (error "program entry is not selected by std-make-spec" entry))
          (with-compiler-inputs projection
            (lambda ()
              (project-compiled-program
                (list entry directory
                  (map (lambda (id) (string->symbol (string-append ":" (symbol->string id)))) identities)
                  gsc-options: options)))))
        .with-clean-outputs:
        (lambda (action)
          (require-spec-identity! (.ref projection 'std-make-spec))
          (def libdir (build-output-directory))
          (call-with-selected-output-lock libdir
            (lambda ()
              (with-admitted-spec projection
                (lambda ()
                  (def products (artifact-files (.ref projection 'compiler-identities) libdir #f))
                  (def (product-exists? path)
                    (using (path : :string)
                      (let (kind (module-source-type path))
                      (when (and kind (not (eq? kind 'regular)))
                        (error "selected clean product is not a regular file" path))
                      (if (eq? kind 'regular) #t #f))))
                  (for-each product-exists? products)
                  ;; Unified Make targets need the same prefix-free directory.
                  (begin0
                    (if foreign?
                      (let (directory (selected-output-source-directory libdir))
                        (create-directory* directory)
                        (parameterize ((current-build-source-directory directory))
                          (action)))
                      (action))
                    (check-output-sources!)
                    ;; Gerbil Make leaves the compiler's numbered dynamic
                    ;; products behind. Remove only the admitted file list.
                    (for-each (lambda (file)
                                (when (product-exists? file)
                                  (delete-file file)))
                              products)))
                check-output-sources!))))
        .compile: (lambda (libdir action)
                    (publication-current!)
                    (issue-build-artifacts
                      (list projection libdir
                        (lambda () (.call projection .with-compiler-inputs action)))))
        .process: (lambda (libdir command)
                   (publication-current!)
                   (process-build-artifacts (list projection libdir command)))
        source-root: root unified-source?: foreign? std-make-spec: build-value admit-current: current!))))
