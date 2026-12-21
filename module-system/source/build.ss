;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Selected Graph/runtime test demand -> observed compiler inputs. No compilation or execution.
(import (only-in :tao3k/yuanxu/module-system/source/link call-with-linked-prepared-guards)
        (only-in :tao3k/yuanxu/module-system/building/configuration-source configuration-request-current/owned)
        (only-in :gerbil/expander current-expander-context make-top-context eval-syntax
                 core-import-module __module-registry expander-context-id module-context-path
                 core-read-module core-expand-module-begin make-module-context
                 core-module->prelude-context module-context? prelude-context?
                 make-prelude-context current-expander-module-prelude
                 current-expander-path current-expander-marks current-expander-phi
                 current-import-expander-phi current-export-expander-phi raise-syntax-error)
        (only-in :tao3k/yuanxu/module-system/building/source-closure
                 for-each-build-module package-library-spec/source-context
                 package-static-library-closure call-with-source-closure-registry)
        (only-in :tao3k/yuanxu/module-system/building/source-package
                 package-prelude-identity call-with-build-source-fallbacks)
        (only-in :tao3k/yuanxu/module-system/building/program-products make-target-spec program-targets make-target? resolve-make-target-inputs StdMakeRowContract)
        (only-in :tao3k/yuanxu/module-system/source/module-binding module-binding-action)
        (only-in :std/string/path path-absolute? path-default-extension subpath?)
        (only-in :std/list/list find foldl)
        (only-in :clan/poo/object/slot-observation without-observation %slot-read-active?)
        (only-in :clan/poo/object/read-route require-read-route!)
        (only-in :clan/poo/object/read-projection owned-read-function-scope?)
        (runtime: :clan/poo/object)
        (only-in :clan/poo/type define-type Type. List)
        (only-in :clan/poo/types/object-contract ObjectContract.)
        (only-in :tao3k/yuanxu/module-system/source/admission admit-module-value! module-source-type module-source-read module-source-name? module-source-admit-current! call-with-module-source-read-cache module-source-observe module-source-object-policy current-module-source-phase current-module-source-observer module-source-measure-operation call-with-module-source-callback)
        (only-in :tao3k/yuanxu/module-system/source/preparation yuanxu-prepare-module-build-source
                 yuanxu-prepare-module-build-source/unit
                 build-target-name yuanxu-prepare-module-retained-source module-compiler-source-owner?
                 module-source-package-info)
        (only-in :tao3k/yuanxu/module-system/source/objects yuanxu-module-source-ref-metadata)
        (only-in :tao3k/yuanxu/module-system/feature/capability-model feature-projection-request?)
        (only-in :tao3k/yuanxu/module-system/source/build-binding
                 current-module-build-phase? current-module-build-selection)
        (only-in :tao3k/yuanxu/module-system/building/package write-selected-package))
(export module-test-source-spec module-build-graph module-build-graph/linked unique-build-inputs retained-build-entries ExternalPackageContributionContract BuildSpecContract
        BuildPublicationContract module-build-admit-context!
        module-build-package-inputs-current! module-build-package-source-check
        module-build-package-source-procedure module-build-package-source-inspector)

(define-type (BuildPublicationContract @ Type.)
  identity: 'module/build-publication
  .element?: (lambda (value)
               (and (object? value) (.slot? value '.restore-build)
                    (procedure? (.ref value '.restore-build)))))
;; Pure make-spec shape and composition. Source/publication authentication
;; remains in the enclosing init-owned boundary, never in a claimed origin tag.
(def BuildSpecContract
  (.cc ObjectContract. identity: 'module/build-spec
    responsibilities:
    (.o module-spec: (List StdMakeRowContract)
        retained-spec: (List StdMakeRowContract)
        spec: (List StdMakeRowContract))
    obligations:
    (lambda (candidate location)
      ;; Count actual obligation execution, not just its caller's wrapper.
      ;; A second validate inside one boundary must count twice as well.
      (module-source-measure-operation 'build-spec-contract
        (lambda ()
          (def spec (.ref candidate 'spec))
          (if (not (equal? spec
                           (append (.ref candidate 'module-spec) (.ref candidate 'retained-spec))))
            (list (.o kind: 'build-spec-merge-mismatch path: (append location '(spec))))
            (let ((seen (make-hash-table)) (issues '()) (index 0))
              (for-each
                (lambda (target)
                  (def kind (if (string? target) gxc: (car target)))
                  (def name (if (string? target) target (cadr target)))
                  (def (note! key)
                    (if (hash-key? seen key)
                      (set! issues
                        (cons (.o kind: 'duplicate-std-make-target
                                  path: (append location (list 'spec index))
                                  target: key first: (hash-ref seen key) repeated: target) issues))
                      (hash-put! seen key target)))
                  ;; STD Make rejects a repeated Scheme source independently
                  ;; of the requested product or its options.
                  (note! (list 'source (path-default-extension name ".ss")))
                  (when (eq? kind exe:)
                    (note! (list 'binary (pgetq bin: (cddr target) (path-strip-directory name)))))
                  (set! index (+ index 1))) spec)
              (reverse issues))))))))
(define-type (ExternalPackageContributionContract @ Type.)
  identity: 'module/external-package
  .element?: (lambda (value)
      (and (object? value)
           (andmap (cut .slot? value <>) '(kind identity .prepare))
           (eq? (.ref value 'kind) 'module/external-package)
           (symbol? (.ref value 'identity))
           (module-source-name? (symbol->string (.ref value 'identity)))
           (procedure? (.ref value '.prepare)))))
(def (confined-build-path root relative)
  (using (root : :string)
    (unless (and (string? relative) (not (path-absolute? relative))
               (andmap module-source-name? (string-split relative #\/)))
    (error "build contribution must name an owner-relative source" root relative))
  (let walk ((directory root) (parts (string-split (path-default-extension relative ".ss") #\/)))
    (let ((path (path-expand (car parts) directory)))
      (unless (eq? (module-source-type path) (if (pair? (cdr parts)) 'directory 'regular))
        (error "build source is missing, non-regular or a symlink" path))
      (if (pair? (cdr parts)) (walk path (cdr parts)) path)))))
(def missing-build-input (gensym 'missing-build-input))
(def (unique-build-inputs (observations : :list))
  (let ((seen (make-hash-table)) (result '()))
    (for-each
     (lambda (entry)
       (let* ((key (car entry)) (val (cdr entry))
              (old (hash-ref seen key missing-build-input)))
         (if (not (eq? old missing-build-input))
           (unless (or (eq? old val) (equal? old val))
             (error "inconsistent build input snapshots" key))
           (begin (hash-put! seen key val) (set! result (cons entry result)))))) observations)
    (reverse result)))
;; Only the Build Graph constructor issues this carrier. It retains no
;; currentness result. A derived graph or a replacement guard cannot use it.
(defstruct build-context-frame (owner guard check) final: #t)

(def (check-context-inputs! graph selected generation sources schemas (cached #f))
  (using ((graph :~ object?) (selected :~ object?) (generation : :string) (sources : :list) (schemas : :list))
    (unless (if cached
            (and (eq? selected (cached graph 'selected-graph))
                 (equal? generation (cached selected 'generation)))
            (and (eq? selected (.ref graph 'selected-graph))
                 (equal? generation (.ref selected 'generation))))
    (error "admission belongs to a different selected Graph"))
  (module-source-admit-current! sources "admission source input changed")
  (module-source-admit-current! schemas "admission Schema input changed")))

(def (current-build-context-frame graph)
  (and (not (or (current-module-source-observer) (%slot-read-active?)))
       (object-construction-current?) (owned-read-function-scope?)
       (with-catch (lambda (_unsupported) #f)
         (lambda ()
           (without-observation
             (lambda ()
               (and (object? graph) (object-instantiated? graph) (object-precedence-ready? graph)
                    (not (object-protocol graph))
                    (begin
                      (require-object-instance-route! graph 'admission-context)
                      (let (value (.ref/cached graph '%admission-frame (lambda () #f)))
                        (and (build-context-frame? value)
                             (eq? graph (build-context-frame-owner value))
                             (eq? (build-context-frame-guard value)
                                  (.ref/cached graph 'admit-current (lambda () #f)))
                             value))))))))))

(def (module-build-admit-context! (graph :~ object?) (selected :~ object?) (generation : :string) (sources : :list) (schemas : :list))
  (def (ordinary!)
    ((.ref graph 'admit-current))
    (check-context-inputs! graph selected generation sources schemas)
    ((.ref graph 'admit-current)))
  (def frame (current-build-context-frame graph))
  (if frame
    ((build-context-frame-check frame) selected generation sources schemas ordinary!)
    (ordinary!)))

;; The producer supplies source rows. The guard body is owned here, so a
;; caller cannot enroll a replacement procedure as a native source check.
(defstruct build-package-source-check (graph invoke) final: #t)
(def (module-build-package-inputs-current! (graph :~ object?) (observed : :list) (inputs : :list))
  (call-with-module-source-read-cache
    (lambda ()
      (.call graph admit-current)
      (module-source-admit-current! observed)
      (module-source-admit-current! inputs))))
(def (module-build-package-source-check (graph :~ object?) (observed : :list) (inputs : :list) (entry : :list)) => build-package-source-check
  (def (invoke)
    (module-build-package-inputs-current! graph observed inputs)
    (module-source-admit-current! entry))
  (make-build-package-source-check graph invoke))
(def (module-build-package-source-procedure check)
  (build-package-source-check-invoke check))
(def (module-build-package-source-inspector) => :procedure
  (lambda (result graph)
    (and (not (or (current-module-source-observer) (%slot-read-active?)))
         (owned-read-function-scope?)
         (with-catch (lambda (_unsupported) #f)
           (lambda ()
             (without-observation
               (lambda ()
                 (and (object? result) (object-instantiated? result)
                      (object-precedence-ready? result) (not (object-protocol result))
                      (begin
                        (require-object-instance-route! result 'package-sources)
                        (let ((check (.ref/cached result '%package-source-check (lambda () #f)))
                              (invoke (.ref/cached result 'sources-current (lambda () #f)))
                              (frame (current-build-context-frame graph)))
                          (and frame (build-package-source-check? check)
                               (eq? graph (build-package-source-check-graph check))
                               (eq? invoke (build-package-source-check-invoke check))
                               invoke)))))))))))

(def (module-build-graph (selected-value :~ object?) (prepare-publication : :procedure) (source-window #f) (source-state #f))
  (module-build-graph/linked selected-value prepare-publication source-window source-state #f))
(def (module-build-graph/linked (selected-value :~ object?) (prepare-publication : :procedure) source-window source-state support)
  (parameterize ((current-module-build-phase? #t)
                 (current-module-build-selection selected-value))
    (module-build-graph/phase selected-value prepare-publication source-window source-state support)))
(def (module-build-graph/phase selected-value prepare-publication source-window source-state support)
  (using ((selected-value :~ object?) (prepare-publication : :procedure))
    (parameterize ((current-module-source-phase 'build-entry))
    ((.ref selected-value 'admit-current)))
  (let ((entry-values '()) (by-path (make-hash-table)) (by-id (make-hash-table-eq))
        (prepared (make-hash-table)) (checks '()) (check-inputs '()) (other '())
        (asset-values '()) (asset-paths (make-hash-table))
        (make-targets (make-hash-table))
        (make-inputs '()) (borrowed-contexts '())
        (executable-targets (make-hash-table))
        (library-sources (make-hash-table))
        (package-values '()) (package-demands '()) (library-demands '()) (package-refused? #f)
        (selected-library-packages #f)
        (package-ids (make-hash-table-eq))
        (cores (make-hash-table-eq)) (owned-graph #f) (graph-policy #f) (entry-construction-intact? (object-construction-current?)))
    ;; Index the selected Core nodes for the build-publication lookup.
    (for-each (lambda (node)
                (when (eq? (.ref node 'kind) 'module-core)
                  (hash-put! cores (.ref node 'owner) (.ref (.ref node 'publication) 'core))))
              (.ref selected-value 'nodes))
    (def (add-check! input)
      (using (input :~ object?)
        (set! check-inputs (cons input check-inputs))
      (set! checks (cons (.ref input 'admit-current) checks))))
    (def (check-current! observed-checks)
      (using (observed-checks : :list)
        (if (and support (pair? observed-checks) (eq? observed-checks checks))
        (call-with-linked-prepared-guards support selected-value
          check-inputs observed-checks bound-input-state)
        (begin
          ((.ref selected-value 'admit-current))
          (for-each (lambda (check) (check)) observed-checks)))))
    (def (current! (site 'build-current))
      (using (site : :symbol)
        (parameterize ((current-module-source-phase site))
        (call-with-module-source-read-cache
          (lambda ()
            ;; Cache only this pure traversal in the enclosing observation
            ;; window. Adding an input changes the key; effects and independent
            ;; currentness calls start fresh windows, never reuse this approval.
            (module-source-observe check-current! checks))))))
    (def (owner-preparation owner)
      (using (owner : :symbol)
        (if (hash-key? prepared owner) (hash-ref prepared owner)
        (let (value (prepare-publication owner))
          (unless (and (.slot? value 'generation)
                       (equal? (.ref value 'generation) (.ref selected-value 'generation))
                       (eq? (.ref value 'identity) owner))
            (error "build source belongs to a different selected Graph" owner))
          (hash-put! prepared owner value)
          (add-check! value) value))))
    (def (add! kind input owner contributor (library? #t))
      (using ((kind : :symbol) (input :~ object?) (owner : :symbol) (contributor : :symbol) (library? : :boolean))
        (let* ((path (if (eq? kind 'publication)
                       (.ref (.ref input 'source) 'value)
                       (.ref input 'path)))
               (compiler-identity (.ref input 'compiler-identity))
               (target (hash-get make-targets path))
               (options (if (and (pair? target) (eq? (car target) gxc:)) (cddr target) '())))
          (when library? (hash-put! library-sources path #t))
          (cond
           ((hash-key? by-path path)
            (let (old (hash-ref by-path path))
              (cond
               ((eq? kind (.ref old 'kind)) (void))
               ((and (eq? 'publication (.ref old 'kind))
                     (eq? kind 'source)
                     (eq? compiler-identity (.ref old 'compiler-identity)))
                (void))
               ((and (eq? 'source (.ref old 'kind))
                     (eq? kind 'publication)
                     (eq? compiler-identity (.ref old 'compiler-identity)))
                (set! entry-construction-intact?
                  (and entry-construction-intact? (object-construction-current?)))
                (let (entry (.o (kind := kind) (path := path) (compiler-identity := compiler-identity)
                                (input := input) (options := options) (owner := owner) (contributor := contributor)))
                  (set! entry-construction-intact?
                    (and entry-construction-intact? (object-construction-current?)))
                  (hash-put! by-path path entry)
                  (hash-put! by-id compiler-identity entry)
                  (add-check! input)
                  (set! entry-values
                    (map (lambda (existing) (if (eq? existing old) entry existing)) entry-values))))
               (else
                (error "conflicting build contributions" path (.ref old 'contributor) contributor)))))
           ((hash-key? by-id compiler-identity)
            (error "duplicate compiler identity in selected build Graph" compiler-identity path
                   (.ref (hash-ref by-id compiler-identity) 'path)))
           (else
            ;; Constant POO slots (:=) share one canonical shape and bypass
            ;; per-slot read-recording thunks natively in gerbil-poo.
            (set! entry-construction-intact?
              (and entry-construction-intact? (object-construction-current?)))
            (let (entry (.o (kind := kind) (path := path) (compiler-identity := compiler-identity)
                            (input := input) (options := options) (owner := owner) (contributor := contributor)))
              (set! entry-construction-intact?
                (and entry-construction-intact? (object-construction-current?)))
              (hash-put! by-path path entry) (hash-put! by-id compiler-identity entry)
              (add-check! input)
              (set! entry-values (cons entry entry-values))))))))
    (def (add-asset! input-value owner-id)
      (using ((input-value :~ object?) (owner-id : :symbol))
        (def file (.ref input-value 'path))
      (def owner (if (.slot? input-value 'owner) (.ref input-value 'owner) owner-id))
      (cond ((hash-get asset-paths file)
             => (lambda (previous)
                  (unless (and (eq? owner (.ref previous 'owner))
                               (equal? (.ref input-value 'source-inputs) (.ref previous 'source-inputs)))
                    (error "conflicting selected configuration asset" file owner))))
            (else
             (def asset (.cc input-value 'owner owner))
             (hash-put! asset-paths file asset)
             (add-check! input-value)
             (set! asset-values (cons asset asset-values))))))
    ;; current! validates the selected context once before these local guards.
    ;; Capturing it again per entry makes each check recursively rewalk all Modules.
    ;; Local guards still re-read bytes/package identity on every boundary.
    (def (prepare-source path (unit #f) (prelude-cache #f))
      (using (path : :string)
        (cond ((hash-get by-path path) => (cut .ref <> 'input))
            (else
             (yuanxu-prepare-module-build-source/unit path void unit prelude-cache
               capture: (lambda (value checker path ready? state)
                          (when state (hash-put! by-id value state)) value))))))
    (def (add-source! path owner contributor (observed-input #f) (library? #t) (unit #f) (prelude-cache #f))
      (using ((path : :string) (owner : :symbol) (contributor : :symbol) (library? : :boolean))
        (add! 'source (or observed-input (prepare-source path unit prelude-cache)) owner contributor library?)))
    ;; Look up the longest selected package prefix at component boundaries.
    (def (selected-native-package identity)
      (using (identity : :symbol)
        (let (name (symbol->string identity))
        (let loop ((separator (string-rindex name #\/)))
          (and separator
               (or (hash-get selected-library-packages (substring name 0 separator))
                   (loop (string-rindex name #\/ (- separator 1)))))))))
    (def (index-selected-native-package! publication owner contributor)
      (using ((publication :~ object?) (owner : :symbol) (contributor : :symbol))
        (def path (.ref (.ref publication 'source) 'value))
      (def binding (module-source-package-info (path-directory path)))
      (when binding
        (let ((package (pgetq package: (cadr binding) #f))
              (root (path-normalize (car binding))))
          (when (symbol? package)
            (let* ((name (symbol->string package))
                   (existing (hash-get selected-library-packages name)))
              (if existing
                (unless (equal? root (.ref existing 'root))
                  (error "selected native package has different source roots" package))
                (hash-put! selected-library-packages name
                  (.o (package := package) (root := root)
                      (owner := owner) (contributor := contributor))))))))))
    ;; Single-epoch POO object owning lazy per-package closure contexts and scan state.
    (def (make-closure-epoch)
      (def packages (make-hash-table))
      (.o (scan-memo := (make-hash-table))
          (risk-memo := (make-hash-table))
          (ssi-cache := (make-hash-table-eq))
          (prelude-cache := (make-hash-table-eq))
          (dir-build-targets := (make-hash-table))
          (.package-context :=
            (lambda (package-root package owner contributor)
              (let ((key (cons package-root package)))
                (or (hash-get packages key)
                    (let ((ctx
                           (.o (root := package-root)
                               (package := package)
                               (prefix := (string-append (symbol->string package) "/"))
                               (source-prefix := (string-append (path-strip-trailing-directory-separator package-root) "/"))
                               language: (package-prelude-identity package-root)
                               (walk-seen := (make-hash-table))
                               (resolve-memo := (make-hash-table-eq))
                               (local-package := (.o (package := package) (root := package-root)
                                                     (owner := owner) (contributor := contributor))))))
                      (hash-put! packages key ctx)
                      ctx)))))))
    (def (extract-static-build-spec forms)
      (let lp ((xs forms))
        (if (not (pair? xs)) #f
          (let ((f (car xs)))
            (or (and (pair? f) (eq? (car f) '.def) (pair? (cdr f)) (eq? (cadr f) 'Build)
                     (let scan ((kv (cddr f)))
                       (and (pair? kv) (pair? (cdr kv))
                            (if (eq? (car kv) defbuild-script:)
                              (let ((obj (cadr kv)))
                                (and (pair? obj) (eq? (car obj) '.o)
                                     (let sk ((okv (cdr obj)))
                                       (and (pair? okv) (pair? (cdr okv))
                                            (if (eq? (car okv) spec:)
                                              (let ((sv (cadr okv)))
                                                (and (pair? sv) (eq? (car sv) 'quote) (pair? (cdr sv)) (list? (cadr sv))
                                                     (cadr sv)))
                                              (sk (cddr okv)))))))
                              (scan (cddr kv))))))
                (lp (cdr xs)))))))
    (def (dir-build-gxc-targets epoch mdir)
      (let ((cache (.ref epoch 'dir-build-targets)))
        (let ((hit (hash-ref cache mdir missing-build-input)))
          (if (not (eq? hit missing-build-input))
            hit
            (let ((res
                   (let ((bpath (path-expand "build.ss" mdir))
                         (ipath (path-expand "interface.ss" mdir)))
                     (and (eq? (module-source-type ipath) 'regular)
                          (eq? (module-source-type bpath) 'regular)
                          (let* ((text (module-source-read bpath))
                                 (forms (with-catch (lambda (_) '())
                                          (lambda ()
                                            (call-with-input-string text
                                              (lambda (p)
                                                (let lp ((acc '()))
                                                  (let ((d (read p)))
                                                    (if (eof-object? d) (reverse acc) (lp (cons d acc))))))))))
                                 (spec (extract-static-build-spec forms)))
                            (when spec
                              (set! make-inputs (cons (cons (path-normalize bpath) text) make-inputs)))
                            (and spec
                                 (let ((tbl (make-hash-table)))
                                   (for-each
                                     (lambda (row)
                                       (when (and (pair? row) (eq? (car row) gxc:) (make-target? row))
                                         (hash-put! tbl (confined-build-path mdir (cadr row)) row)))
                                     spec)
                                   tbl)))))))
              (hash-put! cache mdir res)
              res)))))
    (def (transitive-make-target-for epoch pkg-root path)
      (let ((root-clean (path-strip-trailing-directory-separator pkg-root)))
        (let walk ((dir (path-strip-trailing-directory-separator (path-directory path))))
          (cond
           ((or (string=? dir "") (string=? dir "/")
                (<= (string-length dir) (string-length root-clean))
                (not (string-prefix? root-clean dir)))
            #f)
           ((let ((tbl (dir-build-gxc-targets epoch dir)))
              (and tbl (hash-get tbl path)))
            => (lambda (row) row))
           (else
            (let ((parent (path-strip-trailing-directory-separator (path-directory dir))))
              (if (equal? parent dir) #f (walk parent))))))))
    ;; Package public entries belong to their declaring Module. Gerbil supplies
    ;; the actual import graph; the existing preparer guards every local source.
    ;; Owner-relative roots remain confined and keep their explicit options.
    (def (add-library! epoch publication sources owner contributor (program-source #f))
      (using ((epoch :~ object?) (publication :~ object?) (sources : :list) (owner : :symbol) (contributor : :symbol))
        (def directory (path-directory (.ref publication 'path)))
        (def binding (module-source-package-info directory))
        (def package-root (and binding (path-normalize (car binding))))
        (unless package-root (error "public library entries require runtime package metadata" owner))
        (def package (pgetq package: (cadr binding) #f))
        (unless (symbol? package) (error "public library entries require a runtime package identity" owner))
        (def pkg-ctx ((.ref epoch '.package-context) package-root package owner contributor))
        (def source-prefix (.ref pkg-ctx 'source-prefix))
        (def prefix (.ref pkg-ctx 'prefix))
        (def language (.ref pkg-ctx 'language))
        (def scan-memo (.ref epoch 'scan-memo))
        (def prelude-cache (.ref epoch 'prelude-cache))
        (def entries
          (map (lambda (path)
                 (unless (and (string? path) (string-prefix? source-prefix path))
                   (error "collected source leaves its Gerbil package" owner contributor path))
                 (substring path (string-length source-prefix) (string-length path))) sources))
        (def walk-seen (if program-source (make-hash-table) (.ref pkg-ctx 'walk-seen)))
        (def resolve-memo (.ref pkg-ctx 'resolve-memo))
        (def local-package
          (if (and (eq? owner (.ref (.ref pkg-ctx 'local-package) 'owner))
                   (eq? contributor (.ref (.ref pkg-ctx 'local-package) 'contributor)))
            (.ref pkg-ctx 'local-package)
            (.o (package := package) (root := package-root) (owner := owner) (contributor := contributor))))
        (def (owned? identity) => :boolean
          (if (and (symbol? identity)
                   (or (eq? identity language)
                       (string-prefix? prefix (symbol->string identity))))
            #t #f))
        (def (identity-package identity)
          (and (symbol? identity)
            (let (selected (selected-native-package identity))
              (cond ((and selected (not (eq? package (.ref selected 'package)))) selected)
                    ((owned? identity) local-package)
                    (else selected)))))
        (def (identity-source identity native-package)
          (using (native-package :~ object?)
            (confined-build-path (.ref native-package 'root)
              (build-target-name identity
                (symbol->string (.ref native-package 'package))
                (and (eq? native-package local-package) language)))))
        (def (resolve-package identity)
          (and (symbol? identity)
               (let ((cached (hash-ref resolve-memo identity missing-build-input)))
                 (if (not (eq? cached missing-build-input))
                   cached
                   (let* ((native-package (identity-package identity))
                          (res (and native-package
                                    (cons (path-normalize (identity-source identity native-package))
                                          native-package))))
                     (hash-put! resolve-memo identity res)
                     res)))))
        (for-each
          (lambda (entry)
            (def path (confined-build-path package-root entry))
            (def input (prepare-source path (hash-get scan-memo path) prelude-cache))
            (unless (string-prefix? prefix (symbol->string (.ref input 'compiler-identity)))
              (error "public library entry belongs to another runtime package" path))
            (when (hash-get make-targets path)
              (add-source! path owner contributor input (not (equal? path program-source)))))
          entries)
        (def (admit-source! identity path native-package)
          (unless (or (equal? path program-source)
                      (let (existing (hash-get by-path path))
                        (and existing
                             (eq? 'publication (.ref existing 'kind))
                             (eq? identity (.ref existing 'compiler-identity)))))
            (add-source! path (.ref native-package 'owner) (.ref native-package 'contributor)
                         #f #t (hash-get scan-memo path) prelude-cache)
            (unless (hash-key? make-targets path)
              (let ((explicit-row (transitive-make-target-for epoch package-root path)))
                (if explicit-row
                  (hash-put! make-targets path
                    (resolve-make-target-inputs explicit-row package-root
                      (lambda (input) (set! make-inputs (cons input make-inputs)))))
                  (hash-put! make-targets path (list gxc: (symbol->string identity))))))))
        (def program-externals (and program-source (make-hash-table-eq)))
        (call-with-build-source-fallbacks (list package-root)
          (lambda ()
            (package-static-library-closure package-root package
              (map (cut path-default-extension <> ".ss") entries)
              resolve-package admit-source!
              seen: walk-seen
              scan-memo: scan-memo
              risk-memo: (.ref epoch 'risk-memo)
              ssi-cache: (.ref epoch 'ssi-cache)
              prelude-cache: prelude-cache
              read-source: module-source-read
              before-fallback: (lambda () (call-with-module-source-callback (lambda () (void))))
              on-external!: (if program-externals
                              (lambda (mod-sym) (hash-put! program-externals mod-sym #t))
                              void))
            (when program-externals
              (let ((ext-seen (make-hash-table-eq)))
                (hash-for-each
                  (lambda (mod-sym _present)
                    (let ((ctx (with-catch (lambda (_) #f)
                                 (lambda () (core-import-module mod-sym)))))
                      (when (module-context? ctx)
                        (for-each-build-module ctx
                          (lambda (dep)
                            (set! borrowed-contexts (cons dep borrowed-contexts)))
                          ext-seen))))
                  program-externals)))))))
    (def (add-package! owner contributor projection)
      (using ((owner : :symbol) (contributor : :symbol))
        (admit-module-value! ExternalPackageContributionContract projection selected-value)
      (let* ((publication (owner-preparation owner))
             (metadata (yuanxu-module-source-ref-metadata (.ref publication 'source)))
             (root (or (assq 'module-root metadata) (assq 'module-tree-root metadata)))
             (id (.ref projection 'identity)))
        (unless root (error "external package has no admitted configuration root" owner))
        (when (hash-key? package-ids id)
          (error "conflicting external package contributions" id owner contributor))
        (let (request ((.ref projection '.prepare) (cdr root) (.ref selected-value 'admit-current) publication))
          (unless (and (object? request)
                       (andmap (cut .slot? request <>) '(identity source-inputs input-files admit-current .realize))
                       (eq? (.ref request 'identity) id)
                       (list? (.ref request 'source-inputs))
                       (list? (.ref request 'input-files))
                       (procedure? (.ref request 'admit-current))
                       (procedure? (.ref request '.realize)))
            (error "malformed prepared external package" id owner))
          (hash-put! package-ids id #t)
          (def bound (.cc request 'scope-owner owner))
          (when (.slot? bound '%configuration-check)
            (.ref bound '%configuration-check)
            (.ref bound 'admit-current))
          (set! package-values (cons bound package-values))))))
    (def (add-projections! owner contributor-value projections)
      (using ((owner : :symbol) (contributor-value : :symbol))
        (unless (list? projections) (error "module projections must be a list" contributor-value))
      (for-each
       (lambda (projection)
         (cond
          ((and (object? projection) (.slot? projection 'kind)
                (eq? (.ref projection 'kind) 'module/external-package))
           (set! package-demands
             (cons (lambda () (add-package! owner contributor-value projection)) package-demands)))
          ((list? projection)
           ;; A Module's Build binding is an ordinary std/make specification.
           ;; Keep native product kinds and option values; only source ownership
           ;; and confinement belong to this collection boundary.
           (let* ((publication (owner-preparation owner))
                  (metadata (yuanxu-module-source-ref-metadata (.ref publication 'source)))
                  (root (or (assq 'module-root metadata) (assq 'module-tree-root metadata)))
                  (pub-pkg-root #f))
             (unless root (error "build specification has no admitted source root" owner))
             (call-with-module-source-read-cache
               (lambda ()
                 (for-each
                   (lambda (spec)
                     (unless (make-target? spec) (error "invalid Module Make target" spec))
                     (unless pub-pkg-root
                       (set! pub-pkg-root
                         (car (module-source-package-info (path-directory (.ref publication 'path))))))
                     (let* ((name (if (string? spec) spec (cadr spec)))
                            (kind (if (string? spec) gxc: (car spec)))
                            (options (if (string? spec) '() (cddr spec)))
                            (path (confined-build-path (cdr root) name))
                            (program? (eq? kind exe:))
                            (spec (resolve-make-target-inputs spec
                                    pub-pkg-root
                                    (lambda (input) (set! make-inputs (cons input make-inputs))))))
                       (cond ((hash-get make-targets path)
                              => (lambda (previous)
                                   (if (equal? previous spec)
                                     (error "duplicate Module Make target" owner contributor-value spec)
                                     (error "conflicting Module Make targets" previous spec)))))
                       (when program?
                         (let* ((binary (pgetq bin: options (path-strip-directory name)))
                                (old (hash-get executable-targets binary)))
                           (when old (error "programs share one binary output" binary old path))
                           (hash-put! executable-targets binary path)))
                       (hash-put! make-targets path spec)
                       ;; Traverse actual imports after explicit selected options
                       ;; are known, using the existing native source graph walker.
                       (set! library-demands
                         (cons (list publication (list path) owner contributor-value
                                     (and program? path)) library-demands))))
                   projection)))))
          ((feature-projection-request? projection)
           ;; A build request still needs an admitted concrete build contribution.
           (when (eq? (.ref projection 'projection-id) 'build)
             (error "unresolved build projection request" contributor-value projection))
           (set! other (cons (.o contributor: contributor-value request: projection) other)))
          (else (error "unknown or malformed selected projection" contributor-value projection)))) projections)))
    ;; Resolve target options before enrolling any compiler input. Imports
    ;; and roles may encounter an explicitly configured source in any order.
    (def nodes (.ref selected-value 'nodes))
    (def (collect-node-projections!)
      (for-each
       (lambda (node)
         (let ((owner (.ref node 'owner)) (contributor (.ref node 'identity)))
           (case (.ref node 'kind)
             ((module-core)
              (let* ((publication (.ref node 'publication))
                     (core (.ref publication 'core))
                     (explicit (if (.slot? core 'projections) (.ref core 'projections) '())))
                (when (.slot? publication '__std-make-spec)
                  (let (spec (.ref publication '__std-make-spec))
                    (when (and (list? explicit) (ormap list? explicit))
                      (error "Module Make targets must use only Build.defbuild-script" owner))
                    ;; Plain library roots describe the module's own build.
                    ;; An imported owner contributes its actual import closure,
                    ;; including any explicit compiler options on those inputs.
                    (add-projections! owner contributor
                      (list (if (memq owner (.ref selected-value 'roots))
                              spec (filter pair? spec))))))
                (unless (null? explicit)
                  (add-projections! owner contributor explicit))))
             ((feature)
              (when (.ref node 'interface)
                (set! library-demands
                  (cons (list (owner-preparation owner) (list (.ref node 'interface)) owner contributor)
                        library-demands)))
              (add-projections! owner contributor (.ref (.ref node 'descriptor) 'projections)))
             (else (error "unknown selected Graph node" node))))) nodes))
    (if (current-module-source-observer)
      (collect-node-projections!)
      (call-with-module-source-read-cache collect-node-projections!))
    ;; Package ownership is only needed when walking a native library closure.
    ;; Platform admission and declaration-only Builds need no metadata pass.
    (when (pair? library-demands)
      (set! selected-library-packages (make-hash-table)))
    (for-each
     (lambda (node)
       (when (eq? (.ref node 'kind) 'module-core)
         (let ((owner (.ref node 'owner)) (contributor (.ref node 'identity)))
            (let* ((publication (owner-preparation owner))
                   (core (.ref (.ref node 'publication) 'core))
                   (inputs (and (.slot? publication 'source-dependencies)
                                (.ref publication 'source-dependencies))))
              (when (.slot? core 'build-entries)
                (error "Core build entries are derived from roles; declare only additional projections" owner))
              ;; Preserve the existing compiler order and identity checks. The
              ;; reader has already prepared these roles under its source guard;
              ;; reuse that exact input instead of parsing/retaining it twice.
              (for-each (lambda (path)
                          (add-source! path owner contributor
                            (and inputs
                                 (find (lambda (input)
                                         (equal? (.ref input 'path) path))
                                       inputs))))
                        (.ref publication 'role-sources))
              (when inputs
                (for-each (lambda (input)
                            (if (and (.slot? input 'kind) (eq? (.ref input 'kind) 'data))
                              (add-asset! input owner)
                              (add! 'source input owner contributor)))
                          inputs))
              (add! 'publication publication owner contributor)
              (when selected-library-packages
                (index-selected-native-package! publication owner contributor)))))) nodes)
    (def (demand-program-source request)
      (and (pair? (cddddr request)) (car (cddddr request))))
    (def (coalesce-library-demands demands)
      ;; Coalesce consecutive non-program demands sharing (publication, owner, contributor)
      ;; in O(N) while preserving exact declaration order and keeping program demands distinct.
      (let loop ((rest demands) (acc '()))
        (if (null? rest)
          (map (lambda (group)
                 (if (car group)
                   (cdr group)
                   (let ((req (cdr group)))
                     (list (car req) (reverse (cadr req)) (caddr req) (cadddr req)))))
               (reverse acc))
          (let* ((cur (car rest))
                 (prog (demand-program-source cur)))
            (if (and (not prog)
                     (pair? acc)
                     (not (caar acc))
                     (let (prev (cdar acc))
                       (and (eq? (car cur) (car prev))
                            (eq? (caddr cur) (caddr prev))
                            (eq? (cadddr cur) (cadddr prev)))))
              (let ((prev (cdar acc)))
                (loop (cdr rest)
                  (cons (cons #f
                          (list (car prev)
                                (foldl cons (cadr prev) (cadr cur))
                                (caddr prev)
                                (cadddr prev)))
                        (cdr acc))))
              (loop (cdr rest)
                (cons (if prog
                        (cons #t cur)
                        (cons #f (list (car cur) (reverse (cadr cur)) (caddr cur) (cadddr cur))))
                      acc)))))))
    (when (pair? library-demands)
      (call-with-source-closure-registry
        (lambda () (pair? borrowed-contexts))
        (lambda ()
          (call-with-module-source-read-cache
            (lambda ()
              (let ((epoch (make-closure-epoch)))
                (for-each
                  (lambda (request) (apply add-library! epoch request))
                  (coalesce-library-demands (reverse library-demands)))))))))
    (set! library-demands '())
    (set! selected-library-packages #f)
    (def entry-policy
      (and entry-construction-intact? (module-source-object-policy entry-values)))
    (def (bound-input-state input)
      (or (hash-get by-id input) (and source-state (source-state input))))
    (def (compiler-prefix predicate entries)
      (using ((predicate : :procedure) (entries : :list))
        (let loop ((rest entries) (prefix '()))
        (if (and (pair? rest) (predicate (car rest)))
          (loop (cdr rest) (cons (car rest) prefix))
          (reverse prefix)))))
    (def (with-compiler-source-import entry input importer target identity action)
      ;; The original compiler row owns this exact entry. Do not demand a cold
      ;; input.path getter merely to rediscover its already indexed path.
      (call-with-module-source-callback
        (lambda ()
          (def import-kind
            (with-catch (lambda (_unsupported) #f)
              (lambda ()
                (and (not (current-module-source-observer)) (owned-read-function-scope?)
                 (without-observation
                  (lambda ()
                    (and source-window graph-policy entry-policy
                         (eq? importer core-import-module) (string? target)
                         (object-construction-current?) (graph-policy) (entry-policy)
                         (object? entry) (object-instantiated? entry) (object-precedence-ready? entry)
                         (not (object-protocol entry))
                         (let (path (.ref/cached entry 'path (lambda () #f)))
                           (and (string? path) (eq? entry (hash-get by-path path))
                                (module-compiler-source-owner? owned-graph path)
                                (eq? input (.ref/cached entry 'input (lambda () #f)))
                                (begin
                                  (require-read-route! 'compiler-module-cache __module-registry #f)
                                  (let (context (or (hash-get __module-registry target)
                                                    (hash-get __module-registry (path-normalize target))))
                                    (and (module-context? context)
                                         (eq? identity (expander-context-id context))
                                         (case (.ref/cached entry 'kind (lambda () #f))
                                           ((publication) 'publication)
                                           ((source)
                                            ;; Only this Graph's constructor can
                                            ;; bind a void-context source checker.
                                            ;; Reader-derived inputs keep the full
                                            ;; Link qualification; kind alone is
                                            ;; never a claim of purity.
                                            (let (state (hash-get by-id input))
                                              (and state (state) 'input)))
                                           (else #f))))))))))))))
          (if (not import-kind) (action)
            (module-source-measure-operation 'compiler-import-cache-hit
              (lambda ()
                (if (eq? import-kind 'input)
                  ;; Both original guards still execute. They are precisely
                  ;; check-source! from prepare-build-source with native void.
                  ;; They have no Link/MOP closure to authenticate or skip.
                  (module-source-measure-operation 'compiler-source-input-shared
                    (lambda () (call-with-module-source-read-cache action)))
                  (source-window (list entry) (list input) action bound-input-state))))))))
    (def (with-compiler-source-reads batch action)
      (using ((batch : :list) (action : :procedure))
        (def (owned? entry) => :boolean
        (if (with-catch (lambda (_unsupported) #f)
              (lambda () (without-observation
                (lambda ()
                  (and (object? entry) (object-instantiated? entry) (object-precedence-ready? entry)
                       (not (object-protocol entry))
                       (begin
                         (require-object-instance-route! entry 'compiler-entry)
                         (let (path (.ref/cached entry 'path (lambda () #f)))
                           (and (string? path) (eq? entry (hash-get by-path path))))))))))
          #t #f))
      (def (run segment)
        ;; An intervening foreign entry may have replaced metadata. Recheck the
        ;; captured native policy before EVERY closed segment, not just entry.
        (using (segment : :list)
          (if (not (and (object-construction-current?) graph-policy (graph-policy) (entry-policy)))
          (action segment)
          (let ()
        ;; The final publication's ORIGINAL guards remain outside the shared
        ;; interval. Native MOP replay and all source bytes are fresh there.
        (def boundary
          (without-observation
            (lambda ()
              (foldl (lambda (entry last)
                       (if (eq? (.ref entry 'kind) 'publication) entry last))
                     (car (reverse segment)) segment))))
        (def prefix (compiler-prefix (lambda (entry) (not (eq? entry boundary))) segment))
        (unless (null? prefix)
          (source-window prefix
            (without-observation (lambda () (map (cut .ref <> 'input) prefix)))
            (lambda () (action prefix)) bound-input-state))
        ;; The publication fence itself remains a fresh original guard. Its
        ;; source-only suffix is another segment, not permission to carry this
        ;; interval across the fence. Requalify actual metadata before sharing
        ;; that suffix; its final input remains fresh too. Every entry keeps
        ;; its original position and invokes its original guard exactly once.
        (let (tail (memq boundary segment))
          (action (list (car tail)))
          (when (pair? (cdr tail)) (run (cdr tail))))))))
      (if (not (and source-window entry-policy graph-policy (object-construction-current?)
                    (graph-policy) (entry-policy)
                    (or (null? batch)
                        (module-compiler-source-owner? owned-graph (.ref (car batch) 'path)))))
        (action batch)
        (let loop ((rest batch))
          (unless (null? rest)
            (let (segment (compiler-prefix owned? rest))
              (if (null? segment)
                (begin (action (list (car rest))) (loop (cdr rest)))
                (begin (run segment) (loop (list-tail rest (length segment)))))))))))
    (def (admit-graph! graph (midpoint #f) (midpoint-ready? #f) (fallback #f))
      (using (graph :~ object?)
        (def (ordinary!)
        (current! 'build-admit-before)
        ;; Observe the actual getter/callback boundary, not a reconstructed
        ;; request tree. Position is diagnostic only; do not read identity
        ;; slots here and contaminate a surrounding admission's MOP reads.
        (let loop ((requests (.ref graph 'external-packages)) (position 0))
          (unless (null? requests)
            ;; Request getters, observers and admission procedures may
            ;; change source inputs. The Graph tail must read fresh bytes.
            (call-with-module-source-callback
              (lambda ()
                (let ((observer (current-module-source-observer))
                      (name (list 'build-request position)))
                  (def (admit-request!) ((.ref (car requests) 'admit-current)))
                  (if observer
                    (dynamic-wind
                      (lambda () (observer (list 'admission-stage-start name) 1))
                      admit-request!
                      (lambda () (observer (list 'admission-stage-end name) 1)))
                    (admit-request!)))))
            (loop (cdr requests) (+ position 1))))
        (current! 'build-admit-after))
      (def (gerbil-checks (midpoint-ready? #f))
        (and support (eq? graph owned-graph) graph-policy (graph-policy)
             (object-construction-current?) (owned-read-function-scope?)
             (not (or (current-module-source-observer) (%slot-read-active?)))
             (with-catch (lambda (_unsupported) #f)
               (lambda ()
                 (without-observation
                   (lambda ()
                     ;; Never demand a cold getter or an open request to
                     ;; discover whether its closed half can be used.
                     (let/cc unavailable
                       (def (cached receiver key)
                         (unless (and (object? receiver) (object-instantiated? receiver)
                                      (object-precedence-ready? receiver) (not (object-protocol receiver)))
                           (unavailable #f))
                         (require-object-instance-route! receiver 'configuration-request)
                         (.ref/cached receiver key (lambda () (unavailable #f))))
                       (when midpoint-ready? (midpoint-ready? cached unavailable))
                       (def requests (cached graph 'external-packages))
                       (and (pair? requests)
                            (let (context (cached selected-value 'admit-current))
                              (map (lambda (request)
                                     (or (configuration-request-current/owned
                                           (cached request '%configuration-check)
                                           context (cached request 'admit-current))
                                         (unavailable #f)))
                                   requests))))))))))
      (def configuration-checks (gerbil-checks midpoint-ready?))
      (def (check-request! check!)
        (using (check! : :procedure)
          (module-source-measure-operation 'gerbil-configuration-request
          (lambda ()
            (parameterize ((current-module-source-phase 'build-admit-before)) (check!))
            (for-each (lambda (admit!) (admit!)) configuration-checks)
            (parameterize ((current-module-source-phase 'build-admit-after)) (check!))))))
      (def (fallback!) (if fallback (fallback) (ordinary!)))
      (if configuration-checks
        (call-with-linked-prepared-guards support selected-value check-inputs checks bound-input-state
          (lambda (check!)
            (check-request! check!)
            (when midpoint
              ;; Both checks still run in order. Share the native replay
              ;; protection only around the fixed Context source obligations.
              (midpoint)
              (check-request! check!)))
          fallback!)
        (fallback!))))
    (def (context-frame graph)
      (using (graph :~ object?)
        (make-build-context-frame graph (.ref graph 'admit-current)
        (lambda (selected generation sources schemas fallback)
          (def (ready? cached unavailable)
            (using ((cached : :procedure) (unavailable : :procedure))
              (unless (and (eq? selected (cached graph 'selected-graph))
                         (equal? generation (cached selected 'generation)))
              (unavailable #f))))
          (def (cached receiver key)
            (using ((receiver :~ object?) (key : :symbol))
              (.ref/cached receiver key
              (lambda () (error "admission graph changed within the source check" key)))))
          (admit-graph! graph
            (lambda () (check-context-inputs! graph selected generation sources schemas cached))
            ready? fallback)))))
    (let ((init-inputs
           ;; Finalization only reads the init source. Share the existing pure
           ;; window for its two Graph checks; close it before any consumer can
           ;; demand external packages, runtime imports or publication effects.
           (call-with-module-source-read-cache
             (lambda ()
               (current! 'build-finalize)
               (let* ((path (.ref selected-value 'init-source))
                      (inputs (if (and (string? path) (eq? (module-source-type path) 'regular))
                                (list (cons path (module-source-read path))) '())))
                 (current! 'build-finalize)
                 inputs)))))
      (def graph-construction-intact? (object-construction-current?))
      (def value
        (.o (:: graph) compiler-inputs:
          (unique-build-inputs
           (append init-inputs make-inputs
                   (foldr append '() (map (cut .ref <> 'source-inputs) asset-values))
                   (foldr append '()
                          (map (lambda (entry)
                                 (.ref (.ref entry 'input) 'source-inputs))
                               (reverse entry-values)))))
          selected-graph: selected-value generation: (.ref selected-value 'generation)
          build-publication:
          (let (owners (filter (lambda (owner)
                                (.slot? (hash-ref cores owner) 'build-publication))
                              (hash-keys cores)))
            (cond ((null? owners) #f)
                  ((pair? (cdr owners)) (error "conflicting selected build publications" owners))
                  (else
                   (let (value (.ref (hash-ref cores (car owners)) 'build-publication))
                     (admit-module-value! BuildPublicationContract value selected-value)
                     value))))
          assets: (reverse asset-values)
          .package: (lambda (directory) (write-selected-package graph directory))
          entries: (reverse entry-values) other-projections: (reverse other)
          link-contexts: (reverse borrowed-contexts)
          ;; A compiler input can appear only once in STD Make. A source
          ;; required as a library cannot also be an executable target.
          std-make-targets:
          (filter-map
            (lambda (entry)
              (def path (.ref entry 'path))
              (def target (hash-get make-targets path))
              (cond
               (target
                (when (and (pair? target) (eq? (car target) exe:)
                           (hash-get library-sources path))
                  (error "Module Make source is both a library and an executable" path))
                (cons path target))
               ((hash-get library-sources path)
                (cons path `(gxc: ,path ,@(.ref entry 'options))))
               (else #f)))
            entries)
          ;; A single Graph, with independent compiler and operational demand.
          ;; Compiler projection never prepares provider configuration or scope.
          external-packages:
          (begin
            (when package-refused? (error "external package projection was refused"))
            (with-catch
              (lambda (failure) (set! package-refused? #t) (raise failure))
              (lambda ()
                (parameterize ((current-module-build-phase? #t))
                  (current! 'build-external-before)
                  (for-each (lambda (prepare!) (prepare!)) (reverse package-demands))
                  (current! 'build-external-after)
                  (reverse package-values)))))
          source-inputs:
          (unique-build-inputs
            (append compiler-inputs
                    (foldr append '() (map (cut .ref <> 'source-inputs) external-packages))))
          compiler-current: current!
          .with-compiler-source-reads: with-compiler-source-reads
          .with-compiler-source-import: with-compiler-source-import
          .source-input-state: bound-input-state
          admit-current: (lambda () (admit-graph! graph))
          %admission-frame: (and (eq? graph owned-graph) (context-frame graph))))
      (set! owned-graph value)
      (when (and support graph-construction-intact? (object-construction-current?))
        ;; Publish the closed continuation without demanding any package or
        ;; Context input. Later callers only inspect these warm slots.
        (without-observation (lambda () (.ref value '%admission-frame))))
      (set! graph-policy
        (and graph-construction-intact? (object-construction-current?)
             (module-source-object-policy (list value))))
      value))))

;; Cache a runtime binding, never a Graph or an admission result. Only a
;; nonempty runtime support spec demands the existing artifact producer.
(def test-build-projector
  (delay
    (parameterize ((current-expander-context (make-top-context)))
      (eval-syntax '(import :gerbil/core))
      (eval-syntax '(import (only-in :tao3k/yuanxu/module-system/building/artifacts test-build-projection)))
      (eval-syntax 'test-build-projection))))

;; Discover only the demanded import closure. Never project production entries,
;; evaluate business scopes or scan peer suites to obtain test support.
(def (retained-build-entries specs root (package-prefix : :string) selected capture: (capture #f) programs?: (programs? #f))
  (unless (and (list? specs) (or (null? specs) (and (string? root) (path-absolute? root))))
    (error "retained build entries require a source root" root))
  (let ((seen (make-hash-table)) (selected-inputs (make-hash-table))
        (language (and (pair? specs) (package-prelude-identity root))))
    ;; Resolve each selected path once. Retained libraries overlap the Module
    ;; projection; a scan per library repeated both POO reads and normalization.
    (for-each
      (lambda (entry)
        (hash-put! selected-inputs (path-normalize (.ref entry 'path)) entry)
        (hash-put! selected-inputs (.ref entry 'compiler-identity) entry))
      selected)
    (map
     (lambda (spec)
       (let* ((make-kind (if (pair? spec) (car spec) 'gxc:))
              (parts (if (string? spec) (list spec)
                        (if (and (pair? spec)
                                 (or (eq? make-kind 'gxc:)
                                     (and programs? (eq? make-kind 'exe:)))) (cdr spec)
                            (error "retained entry must be a Scheme target" spec))))
              (name (and (pair? parts) (car parts)))
              (raw-options (and (pair? parts) (cdr parts)))
              (program? (eq? make-kind 'exe:))
              (explicit-bin? (and program? (pair? raw-options) (eq? (car raw-options) bin:)))
              (bin-name (and program?
                         (if explicit-bin?
                           (and (pair? (cdr raw-options)) (cadr raw-options))
                           (and (string? name) (path-strip-directory name)))))
              (options (if explicit-bin? (and bin-name (cddr raw-options)) raw-options)))
         (unless (and (make-target? spec) (list? options)
                      (andmap module-source-name? (string-split name #\/))
                      (not (string-suffix? ".ss" name)))
           (error "invalid retained Scheme target" spec))
         (when (and program? (not (and (string? bin-name) (module-source-name? bin-name))))
           (error "retained program requires a safe bin name" spec))
         ;; Check every unresolved component; normalization must not hide links.
         (def path
           (path-normalize
            (let walk ((directory root) (parts (string-split (string-append name ".ss") #\/)))
             (let (file (path-expand (car parts) directory))
               (unless (eq? (module-source-type file) (if (pair? (cdr parts)) 'directory 'regular))
                 (error "retained source is missing, non-regular or a symlink" file))
               (if (pair? (cdr parts)) (walk file (cdr parts)) file)))))
         (def old (hash-get selected-inputs path))
         (def input (if old (.ref old 'input)
                                 ;; Ordinary retained files own their source/package guards.
                                 ;; The projection checks its selected Graph once at each
                                 ;; independent boundary; do not attach that whole Graph
                                 ;; replay to every file (including every read of its fields).
                                 (yuanxu-prepare-module-retained-source path void capture: capture)))
         (def compiler-identity (.ref input 'compiler-identity))
         ;; Authenticate explicit source identity before expanding its imports.
         ;; An impostor with copied forms must not enter dependency discovery.
         (def selected-input (hash-get selected-inputs compiler-identity))
         (when (and selected-input
                    (not (equal? path (path-normalize (.ref selected-input 'path)))))
           (error "conflicting compiler inputs" compiler-identity))
         (unless (equal? name (build-target-name compiler-identity package-prefix language))
           (error "retained source path and compiler identity disagree" name compiler-identity))
         (when (hash-key? seen compiler-identity)
           (error "duplicate retained compiler target" compiler-identity))
         (hash-put! seen compiler-identity #t)
         (when (and old (not program?) (not (equal? options (.ref old 'options))))
           (error "conflicting retained compiler options" compiler-identity))
         (def kind 'source)
         (def owner 'build)
         (def contributor 'retained)
         ;; Retain the program product even when its source is already selected.
         ;; Returning old here silently changes an executable into a library.
         (if program?
           (.o kind path input options compiler-identity owner contributor make-kind bin-name)
           (or old (.o kind path input options compiler-identity owner contributor))))) specs)))
;; This is compiler-input analysis, not module loading. Read package/prelude
;; metadata and expand the COMPLETE body with Gerbil, including generated and
;; phase-shifted imports. The private context is never installed in the loader,
;; given an evaluator or exposed as a publication capability. Imported modules
;; still go through core-import-module and retain their canonical identities.
(def (test-input-context path)
  (using (path : :string)
    (when (member path (current-expander-path))
    (raise-syntax-error #f "Cyclic expansion"
      (append (member path (reverse (current-expander-path))) (list path))))
  (parameterize ((current-expander-context (make-top-context))
                 (current-expander-marks '())
                 (current-expander-phi 0)
                 (current-expander-path (cons path (current-expander-path)))
                 (current-import-expander-phi #f)
                 (current-export-expander-phi #f))
    (let-values (((prelude identity namespace body) (core-read-module path)))
      (def super
        (cond ((prelude-context? prelude) prelude)
              ((module-context? prelude) (core-module->prelude-context prelude))
              ((string? prelude) (core-module->prelude-context (core-import-module prelude)))
              ((not prelude) (or (current-expander-module-prelude) (make-prelude-context #f)))
              (else (error "unsupported runtime module prelude" path prelude))))
      (def context (make-module-context identity super namespace path))
      (core-expand-module-begin body context)
      context))))

(def (module-test-source-spec view (demand :~ object?) (root : :string) (entry-source : :string) (retained : :list := '()))
  ((.ref demand 'admit-current))
  (def entry (yuanxu-prepare-module-retained-source entry-source void))
  (def package-prefix
    (path-strip-trailing-directory-separator
      (path-directory (symbol->string (.ref entry 'compiler-identity)))))
  (def prefix (string-append package-prefix "/"))
  (def files (map path-normalize (.ref demand 'spec)))
  (def prepared (make-hash-table))
  (def observations (.ref entry 'source-inputs))
  (def entries '())
  (def support-contexts '())
  (def compiler-observations (.ref entry 'source-inputs))
  (def compiler-targets
    (retained-build-entries
      (map (lambda (target)
             (resolve-make-target-inputs target root
               (lambda (input)
                 (set! observations (cons input observations))
                 (set! compiler-observations (cons input compiler-observations)))))
           retained)
      root package-prefix '() programs?: #t))
  (def targets-by-identity (make-hash-table-eq))
  (def static-inputs-api
    (module-binding-action "tao3k/yuanxu/module-system/source/static-inputs" 'module-static-compiler-inputs))
  (def (input! path)
    (using (path : :string)
      (def normalized (path-normalize path))
    (def input
      (or (hash-get prepared normalized)
          (let (value (yuanxu-prepare-module-retained-source normalized void))
            (hash-put! prepared normalized value)
            (set! observations (append (.ref value 'source-inputs) observations))
            value)))
    ((.ref input 'admit-current))
    input))
  (for-each
    (lambda (target)
      (def input (input! (.get target path)))
      (hash-put! targets-by-identity (.get target compiler-identity) target)
      (set! compiler-observations
        (append (.ref input 'source-inputs) compiler-observations)))
    compiler-targets)
  (def (std-make-spec entry)
    (using (entry : :pair)
      (def target (hash-get targets-by-identity (car entry)))
    (if target (make-target-spec target (cdr entry)) `(gxc: ,(cdr entry)))))
  (def (external-observations path)
    (using (path : :string)
      (if (equal? (path-extension path) ".ss")
      (.ref (input! path) 'source-inputs)
      (list (cons path (module-source-read path))))))
  ;; Derive each demanded package from the runtime header/package snapshot.
  ;; External selected owners keep their own identities; no catalog is scanned.
  (def packages (list (cons root package-prefix)))
  (for-each
    (lambda (file)
      (def input (input! file))
      (def metadata
        (find (lambda (row) (and (cdr row) (string=? (path-strip-directory (car row)) "gerbil.pkg")))
          (.ref input 'source-inputs)))
      (when metadata
       (let* ((directory (path-directory (car metadata)))
              (relative (substring file (string-length directory) (- (string-length file) 3)))
              (id (symbol->string (.ref input 'compiler-identity))))
        (unless (string-suffix? relative id)
          (error "test compiler identity has no package-relative source target" file id))
        (def namespace
          (path-strip-trailing-directory-separator
            (substring id 0 (- (string-length id) (string-length relative)))))
        (unless (assoc directory packages)
          (set! packages (cons (cons directory namespace) packages)))))) files)
  (parameterize ((current-expander-context (make-top-context)))
    (def seen (make-hash-table-eq))
    (for-each
      (lambda (file)
        (input! file)
        (for-each-build-module (test-input-context file)
          (lambda (context)
            (def id (expander-context-id context))
            (def name (and (symbol? id) (symbol->string id)))
            (def path (module-context-path context))
            (when (and (string? path) (eq? (module-source-type path) 'regular))
              (let (package
                (and name (find (lambda (entry)
                  (string-prefix? (string-append (cdr entry) "/") name)) packages)))
              (if (and package
                       (equal? (path-normalize path)
                         (path-normalize (path-expand
                           (string-append (build-target-name id (cdr package)) ".ss")
                           (car package)))))
                (let* ((target (build-target-name id (cdr package)))
                       (expected (path-expand (string-append target ".ss") (car package)))
                       (input (input! expected)))
                  (unless (and (equal? (path-normalize path) (path-normalize expected))
                               (eq? id (.ref input 'compiler-identity)))
                    (error "test dependency does not match current package source" id path expected))
                  ;; A Harness input is normally interpreted. If the same
                  ;; owner explicitly declares it as a library, honor that
                  ;; target when it is in this demand's compiler closure.
                  (when (or (hash-key? targets-by-identity id)
                            (not (member (path-normalize expected) files)))
                    ;; std/make resolves BOTH sources and expected products
                    ;; from this projection's root/prefix. A nested gerbil.pkg
                    ;; may identify the source without changing that Make root.
                    ;; Absolute targets discard libdir during path-expand and
                    ;; make valid outputs appear missing on every warm run.
                    (let (make-target (build-target-name id package-prefix))
                      (unless (equal? (path-normalize expected)
                                      (path-normalize
                                        (path-expand (string-append make-target ".ss") root)))
                        (error "test dependency requires its package-owned runtime Make root" id expected root))
                      (set! entries
                        (cons (cons id make-target) entries))
                      (set! support-contexts (cons context support-contexts)))))
                ;; Observe actual external interfaces, never their entire catalog.
                (set! observations (append (external-observations path) observations))))))
          seen)) files))
  ;; Bind products to the compiler closure of the admitted libraries. A Suite
  ;; participates only if it is a declared target or an actual compiler input
  ;; (including for-syntax imports); its role as a Harness input is separate.
  (def programs
    (program-targets (filter (lambda (target) (assq (.get target compiler-identity) entries)) compiler-targets)))
  (def compiler-contexts '())
  (let (seen (make-hash-table-eq))
    (for-each
      (lambda (context)
        (for-each-build-module context
          (lambda (dependency)
            (when (pair? programs) (set! compiler-contexts (cons dependency compiler-contexts)))
            (def path (module-context-path dependency))
            (when (string? path)
              (let (input (hash-get prepared (path-normalize path)))
                (if input
                  (set! compiler-observations
                    (append (.ref input 'source-inputs) compiler-observations))
                  (when (eq? (module-source-type path) 'regular)
                    (set! compiler-observations
                      (append (external-observations path) compiler-observations)))))))
          seen))
      support-contexts))
  (def identities (map car (reverse entries)))
  (def borrowed-static
    (if (pair? programs) (static-inputs-api (list compiler-contexts identities)) '()))
  (def static-guards (map (lambda (input) (.get input admit-current)) borrowed-static))
  (def static-observations (map (lambda (input) (cons (.get input path) (.get input contents))) borrowed-static))
  (def inputs (unique-build-inputs (append static-observations observations)))
  (def compiler-inputs (unique-build-inputs (append static-observations compiler-observations)))
  (def (selected-graph!)
    ;; The init owner supplies a runtime thunk. Merely projecting an empty
    ;; support spec must not evaluate every selected Module declaration.
    (def selected (.ref (if (procedure? view) (view) view) 'selected-graph))
    (unless (eq? selected (.ref demand 'selected-graph))
      (error "test demand belongs to another selected graph"))
    selected)
  (def (current!)
    ;; This source-only guard does not acquire the production build graph.
    ((.ref demand 'admit-current))
    (for-each (lambda (check!) (check!)) static-guards)
    (call-with-module-source-read-cache
      (lambda ()
        (hash-for-each (lambda (_path input) ((.ref input 'admit-current))) prepared)
        (module-source-admit-current! inputs))))
  (current!)
  (def source
    (.o selected-graph: (selected-graph!) demand-source: demand
        compiler-identities: identities source-inputs: compiler-inputs
        program-targets: programs static-inputs: borrowed-static
        source-root: root spec: (map std-make-spec (reverse entries))
        admit-current: current!))
  ;; No products means no compiler/signing authority. Keep the same source and
  ;; selected-Graph guards without importing the artifact implementation.
  (if (null? entries) source
    (let (projection ((force test-build-projector) source))
      ;; Import/initialization is not a pure source-check window.
      (current!)
      projection)))
