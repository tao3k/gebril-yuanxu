;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Generation-local linking over admitted source capabilities. The filesystem source adapter remains separate from runtime loading.
(import (only-in :std/list/list delete-duplicates/hash foldl)
        (only-in :clan/poo/object/prototype-map prototype-map prototype-map-ref prototype-map-put)
        (only-in :clan/poo/object/slot-observation without-observation %slot-read-active?
                 slot-read-observers-compatible?)
        (only-in :clan/poo/object/read-projection owned-read-function-scope?)
        (runtime: :clan/poo/object)
        :tao3k/yuanxu/module-system/source/objects
        :tao3k/yuanxu/module-system/source/publication
        :tao3k/yuanxu/module-system/source/admission
        (only-in :tao3k/yuanxu/module-system/source/module-binding module-binding-action)
        :tao3k/yuanxu/module-system/source/selection
        (only-in :tao3k/yuanxu/module-system/feature/scope
                 compose-module-features module-feature-scope-contract)
        :tao3k/yuanxu/module-system/source/preparation
        (only-in :tao3k/yuanxu/module-system/source/role-preludes
                 current-yuanxu-role-preludes yuanxu-collect-context-role-preludes)
        :tao3k/yuanxu/module-system/source/directory
        (only-in :tao3k/yuanxu/module-system/source/reader-support call-with-publication-reads
                 merge-publication-root-segments)
        (only-in :tao3k/yuanxu/module-system/source/build-binding current-module-build-phase?))
(import (only-in :tao3k/yuanxu/module-system/building/source-package call-with-build-input-path))
(export yuanxu-load-modules module-namespace-project module-program-namespace module-program-feature call-with-linked-prepared-guards
        linked-configuration-guard-active?)

;; Closed, branch-local projection of an admitted POO capability. Bindings are
;; ordinary POO metadata: exposed slot -> source slot symbol. The permitted
;; names constrain TARGETS, so a renamed hidden slot cannot acquire a getter.
;; No source value is read until native .get demands the projected slot.
(def (module-namespace-project source bindings permitted)
  (unless (and (object? source) (object? bindings)
               (list? permitted) (andmap symbol? permitted))
    (error "namespace projection requires POO bindings and permitted source names"))
  (def allowed
    (module-source-measure-operation 'namespace-permitted-index
      (lambda ()
        (def index (make-hash-table-eq))
        (for-each (lambda (name)
                    (unless (.slot? source name)
                      (error "permitted namespace target is absent" name))
                    (hash-put! index name #t))
                  permitted)
        index)))
  (def exposed
    (module-source-measure-operation 'namespace-enumeration (lambda () (.all-slots bindings))))
  ;; Each admitted row already knows its target. Compile that target into the
  ;; native slot spec; neither the permit index nor an alias map survives here.
  (let project ((remaining exposed) (slots '()))
    (if (null? remaining)
      (module-source-measure-operation 'namespace-slot-construction
        (lambda () (make-object slots: (reverse slots))))
      (let* ((name (car remaining))
             (target (module-source-measure-operation 'namespace-metadata-getter
                       (lambda () (.ref bindings name)))))
        (unless (and (symbol? name) (symbol? target))
          (error "namespace binding requires symbol names" name target))
        (if (hash-get allowed target)
          (project (cdr remaining)
            (cons (module-source-measure-operation 'namespace-alias-slot-spec
                    (lambda () (cons name ($thunk-slot-spec (lambda () (.ref source target))))))
                  slots))
          (project (cdr remaining) slots))))))

;; Namespace/selection does not construct a build Graph. Keep the existing
;; runtime lazy slot as the demand boundary, including source-only bootstrap.
;; Compiler coverage still includes source/build via build-projection's root.
;; Export admission owns its Gerbil import. Selecting build targets neither
;; publishes an export nor needs the artifact issuer's compiler closure.
(def export-publication
  (module-binding-action "tao3k/yuanxu/admission/publication" 'selected-export-publication))
(def build-graph-producer
  (module-binding-action "tao3k/yuanxu/module-system/source/build" 'module-build-graph/linked))
(def module-test-source
  (module-binding-action "tao3k/yuanxu/module-system/building/test-projection" 'module-owner-test-projection))
(def build-package-source-inspector
  (module-binding-action "tao3k/yuanxu/module-system/source/build" 'module-build-package-source-inspector))
(def publication-reader-producer
  (module-binding-action "tao3k/yuanxu/module-system/source/reader" 'module-publication-reader))
(def graph-convergence-runner
  (module-binding-action "tao3k/yuanxu/module-system/convergence/bridge" 'converge-selected-graph))
(def graph-runtime-overlay-runner
  (module-binding-action "tao3k/yuanxu/module-system/convergence/bridge" 'apply-graph-runtime-overlay))
(def (make-publication-reader)
  ;; The linker can enumerate or use a supplied reader without importing
  ;; the native Reader. reader-ref owns its independent entry and return.
  (publication-reader-producer '()))
;; Only this linker constructs a batch capability. Build receives its
;; selected-Graph identity, never an author-supplied execution callback.
(defstruct linked-prepared-guards (selection check) final: #t)
;; Scope authority for the closed request half, revoked on exit. The
;; ordinary request check and every external effect stay outside this scope.
(def linked-configuration-guard (make-parameter #f))
(def (linked-configuration-guard-active? guard) => :boolean
  (if (and (linked-configuration-guard) (eq? guard (linked-configuration-guard))) #t #f))
(def (call-with-linked-prepared-guards support selection (inputs : :list) (checks : :list) (input-state :? :procedure) (closed #f) (fallback #f))
  (unless (and (linked-prepared-guards? support)
               (eq? selection (linked-prepared-guards-selection support)))
    (error "prepared source guards belong to a different selected Graph"))
  (using ((support :- linked-prepared-guards))
    ((linked-prepared-guards-check support) inputs checks input-state closed fallback)))
;; Private admission carrier, not another namespace or semantic Graph. The
;; dependency list is the final receiver's already demanded symbol projection.
(defstruct linked-publication
  (source value evidence dependencies metadata-current metadata-entry metadata-tail metadata-roots closed-candidate?)
  final: #t)
(defstruct linked-preparation (value metadata) final: #t)
(defstruct linked-selection (graph guard state) final: #t)
(defstruct protected-source-frame (roots current? checkpoints) final: #t)
;; A realized scope remains inspectable as a complete package value. Bind its
;; direct POO overrides onto the selected source scope, retaining that source's
;; prototypes and exact Contract declarations instead of importing another
;; evaluation context's ancestors. Ordinary scope admission still runs after it.
(def (bind-package-scope source-scope package-scope)
  (using ((source-scope :~ object?) (package-scope :~ object?))
    (.mix slots: (object-slots package-scope)
        defaults: (object-defaults package-scope) source-scope)))
;; Attribute effect boundaries without retaining their results or source reads.
(def (observe-link-stage stage thunk (current! #f))
  ;; Scope callbacks are separate effect boundaries. The check after a
  ;; successful callback runs before a later Contract/factory can restore its
  ;; changed source. Exceptions retain their original cause; no result or
  ;; currentness verdict is retained. Metadata selection does not call this
  ;; guarded business-scope path.
  (using (thunk : :procedure)
    (def stage-name (if (pair? stage) (car stage) stage))
  (def (check! boundary)
    (using (boundary : :symbol)
      (when current!
      (module-source-measure-operation (list 'scope-current stage-name boundary)
        (lambda () (call-with-module-source-fresh-reads current!))))))
  (def (invoke)
    (check! 'before-body)
    (let (value (module-source-measure-operation stage-name
                 (lambda ()
                   ;; Keep owner-qualified counts in the existing private
                   ;; accounting table, without installing an open observer.
                   (if (pair? stage) (module-source-measure-operation stage thunk) (thunk)))))
      (check! 'after-body)
      value))
  (let (observer (current-module-source-observer))
    (if (not observer) (invoke)
      (begin
        ;; Observer delivery is itself open. Do not carry a checked entry
        ;; across start delivery, or accept mutations made by end delivery.
        (check! 'before-observer)
        (let ((body-failed? #f) (body-failure #f))
         (let (value
              (dynamic-wind
                (lambda () (observer (list 'link-stage-start stage) 1))
                (lambda ()
                  (with-catch
                    (lambda (cause)
                      (set! body-failed? #t)
                      (set! body-failure cause)
                      (raise cause))
                    invoke))
                (lambda ()
                  (with-catch
                    (lambda (cause)
                      ;; End delivery runs during unwinding too. Keep BOTH
                      ;; actual causes, including a raised #f, in the existing
                      ;; Error payload rather than replacing the first error.
                      (if body-failed?
                        (error "module link stage and observer failed" stage body-failure cause)
                        (raise cause)))
                    (lambda () (observer (list 'link-stage-end stage) 1))))))
          (check! 'after-observer)
          value)))))))
;; Capture the callback body only. Selection guards and observer delivery keep
;; their own checks and never become the callback's local dependencies.
(def (observe-supported-link-stage stage action current! retain!)
  (using ((action : :procedure) (current! : :procedure) (retain! : :procedure))
    (observe-link-stage stage
    (lambda ()
      (call-with-collected-module-sources
        (lambda (sources-current!)
          (call-with-publication-reads action
            (lambda (results reads-current! _roots)
              (retain! (lambda ()
                         (with-catch
                           (lambda (cause)
                             (error "module link slot support changed" stage cause))
                           reads-current!)
                         (sources-current!)))
              results)))))
    current!)))

(def (module-id-parts id)
  (using (id : :symbol)
    (let (parts (string-split (symbol->string id) #\/))
    (unless (and (pair? parts)
                 (andmap (lambda (part) (and (> (string-length part) 0)
                                             (not (member part '("." ".."))))) parts))
      (error "invalid qualified module identity" id))
    (map string->symbol parts))))
(def (scope-tree rows resolve)
  (using ((rows :- :list) (resolve : :procedure))
    (let (names (delete-duplicates/hash (map caar rows) from-end?: #t))
    ;; Index only immutable namespace metadata. Original row occurrences remain
    ;; in source order; no scope resolver, Contract or business role runs here.
    ;; Native ordered maps avoid scanning every sibling for each cold name.
    (def groups
      (foldl (lambda (row index)
               (let (name (caar row))
                 (prototype-map-put index name
                   (cons row (prototype-map-ref index name '())))))
             (prototype-map '()) rows))
    (object<-fun
     (lambda (name)
       (let* ((children (reverse (prototype-map-ref groups name '())))
              (leaves (filter (lambda (row) (null? (cdar row))) children)))
         (cond
          ((and (pair? leaves) (pair? (cdr children)))
           (error "module namespace has a leaf/branch collision" name))
          ((pair? leaves)
           (let (leaf (cdar leaves))
             (if leaf (resolve leaf) (.o))))
          (else (scope-tree (map (lambda (row) (cons (cdar row) (cdr row))) children)
                            resolve)))))
     keys: names))))
;; Compare native declaration facts before projecting qualified identities.
;; Relabeling must never hide a forged owner or a changed dependency contract.
(def (module-program-feature value (owner : :symbol) (name : :symbol) (expected : :list) (id : :symbol) (qualified : :symbol) (constraints : :list))
  (def declaration (module-feature-declaration value owner name))
  (for-each
    (lambda (row)
      (unless (equal? (.ref declaration (car row)) (cdr row))
        (error "compiled Feature declaration changed" id (car row)))) expected)
  (.cc declaration 'feature-id id 'owner-module-id qualified
    'requires (car constraints) 'optional-requires (cadr constraints) 'conflicts (caddr constraints)
    'implied-modules (if (pair? (cdddr constraints)) (cadddr constraints) '())))

;; A compiler publication supplies native bindings, not filenames or a reader.
;; Keep dependency linking, Feature refinement and value Contracts in the same
;; linker as source consumption. Only the source acquisition capability differs.
(def (module-program-namespace (identity : :symbol) (publications :~ object?) (decision-rows : :list) (namespace-rows : :list)
                               (module-order #f)
                               global-profiles: (g-profiles '())
                               module-profiles: (m-profiles '()))
  (def ids (or module-order (.all-slots publications)))
  (def generation (symbol->string identity))
  (def signed-feature-roots (map car (filter (lambda (row) (pair? (cdr row))) decision-rows)))
  (def context
    (.o generation module-ids: ids selected: ids denied-modules: '()
        feature-roots: signed-feature-roots
        intent:
        (.o mode: 'explicit
            global-profiles: g-profiles
            decisions: (map (lambda (row)
                              (let* ((rid (car row))
                                     (mp (assq rid m-profiles)))
                                (.o identity: rid
                                    profiles: (if mp (cdr mp) '())
                                    selection: (.o selection-flags: (cdr row)))))
                            decision-rows))
        current?: (lambda (requested) (equal? requested generation))
        locate:
        (lambda (id)
          (unless (memq id ids) (error "Module is outside compiled closure" id))
          (make-yuanxu-module-generated-source (symbol->string id)))
        compiled-leaves: publications
        import-owners:
        (lambda (source)
          (.ref (.ref publications (string->symbol (yuanxu-module-source-ref-value source))) 'imports))
        namespace: (lambda (resolve) (scope-tree namespace-rows resolve))
        read-publication:
        (lambda (source)
          (def id (string->symbol (yuanxu-module-source-ref-value source)))
          (unless (memq id ids) (error "publication is outside compiled Module closure" id))
          (def descriptor (.ref publications id))
          (def value (.ref descriptor 'publication))
          ;; The compiler resolved this export in its native owner Context.
          ;; A changed runtime declaration cannot be relabeled as that owner.
          (unless (eq? (.ref value 'identity) (.ref descriptor 'declaration))
            (error "compiled Module declaration identity changed" id))
          (def declared-features
            (if (.slot? value 'features) (.ref value 'features) '()))
          (def names (cond ((list? declared-features) declared-features)
                           ((object? declared-features) (.all-slots declared-features))
                           (else (error "invalid compiled Module Feature inventory" id))))
          (unless (equal? names (.all-slots (.ref descriptor 'features)))
            (error "compiled Module Feature inventory changed" id))
          (if (and (.slot? descriptor 'implied-features) (pair? (.ref descriptor 'implied-features)))
            (.cc value 'identity id 'features (.ref descriptor 'features)
                 'implied-features (.ref descriptor 'implied-features))
            (.cc value 'identity id 'features (.ref descriptor 'features))))))
  (def selection (yuanxu-load-modules context))
  (if module-order selection (.ref selection 'modules)))

(def (yuanxu-load-modules source read-publication: (publication-reader #f)
                           module-view: (module-view #f)
                           build-selection: (build-selection #f))
  (load-module-source source publication-reader module-view make-publication-reader
    build-selection))
(def (load-module-source source publication-reader module-view reader-maker build-selection)
  (using (reader-maker : :procedure)
    (when (current-module-build-phase?)
    (error "Module build phase cannot reload the root module selection"))
  (if (and (string? source) (not publication-reader))
     (let ((reader #f) (context-construction-intact? (object-construction-current?)))
       ;; Namespace discovery owns only directory/init observations. Construct
       ;; the runtime interpreter and its Gerbil support on the first publication
       ;; demand, not while enumerating names or making inert module views.
       ;; This is the SAME reader/session, never a second Graph or approval.
       (def (reader-ref slot)
         (using (slot : :symbol)
           (unless reader
           (unless (original-current? (.ref context 'generation))
             (error "stale module scope generation" (.ref context 'generation)))
           (set! reader (module-source-measure-operation 'reader-bootstrap reader-maker))
           ;; A refresh's deferred factory can still reference the previous
           ;; reader. The new reader now owns the exact transfer associations.
           (set! reader-maker #f)
           ;; Runtime Gerbil bootstrap may initialize code. No directory approval
           ;; crosses that boundary, even before the first candidate is read.
           (unless (original-current? (.ref context 'generation))
             (error "stale module scope generation" (.ref context 'generation))))
         (.ref reader slot)))
       (def collected-role-preludes #f)
       (def (resolve-role-preludes!)
         (unless collected-role-preludes
           (set! collected-role-preludes
                 (call-with-module-source-read-cache
                   (lambda () (yuanxu-collect-context-role-preludes context)))))
         collected-role-preludes)
       (def (with-role-preludes thunk)
         (parameterize ((current-yuanxu-role-preludes resolve-role-preludes!))
           (thunk)))
       (def context
         (module-source-measure-operation 'directory-context
           (lambda ()
             (module-directory-context source
               (lambda args (with-role-preludes (lambda () (apply (reader-ref 'read) args))))
               publication-prepares-source?: #t build-selection: build-selection))))
       (def original-current? (.ref context 'current?))
       (.+ (link-module-context
        (.+ context (.o publication-inputs:
                       (lambda args (apply (reader-ref 'inputs) args))
                       publication-preparation:
                       (lambda args (with-role-preludes (lambda () (apply (reader-ref 'preparation) args))))
                       current?: (lambda (generation)
                                  (when reader ((.ref reader 'admit-current)))
                                  (original-current? generation))))
        #f #f module-view #f #f
        (lambda args (with-role-preludes (lambda () (apply (reader-ref 'read-located) args)))) original-current?
        (lambda args (with-role-preludes (lambda () (apply (reader-ref 'read-candidate) args))))
        (.ref context 'candidate-current?)
        (lambda (input (path #f))
          (and context-construction-intact? reader ((reader-ref 'metadata-state) input path)))
        (lambda ()
          (and context-construction-intact? reader ((reader-ref 'read-only-current?))))
        (.ref context '%candidate-guard)
        resolve-role-preludes!)
         (.o .refresh:
           (lambda ()
             ;; A fresh directory graph owns selection, publication and every
             ;; admission. Only native role contexts are offered by the reader;
             ;; its transfer checks the new graph's actual source authority.
             (load-module-source source #f module-view
               (if reader (lambda () ((.ref reader '.fork))) make-publication-reader)
               build-selection)))))
     (link-module-context
       (if (string? source)
         (module-directory-context source publication-reader
           build-selection: build-selection) source)
       #f #f module-view))))
(def (link-module-context context-value (realization #f) (original-graph #f) (module-view #f)
                          (source-publications #f) (source-prepared #f) (read-located #f)
                          (location-current? #f) (candidate-read #f) (candidate-location-current? #f)
                          (input-metadata-state #f) (reader-read-only-current? #f)
                          (directory-candidate-guard #f)
                          (role-prelude-resolver #f))
  (observe-link-stage 'context-admission
    (lambda () (admit-module-value! ModuleScopeContextContract context-value context-value)))
  (let ((cache (make-hash-table))
        (leaves (make-hash-table-eq))
        (test-sources (make-hash-table-eq))
        (prepared (or source-prepared (make-hash-table)))
        (publications (or source-publications (make-hash-table)))
        (graphs (make-hash-table))
        (init-selection #f)
        (active (make-hash-table))
        (failed? #f)
        (generation-value (.ref context-value 'generation)))
    (def paired-context-current?
      (and read-located (module-source-object-policy (list context-value))))
    (def selection-tail (make-parameter #f))
    (def protected-preparations (make-parameter #f))
    (def package-source-inspector
      (and realization original-graph (build-package-source-inspector '())))
    (def (source-current?)
      ((.ref context-value 'current?) generation-value))
    (def (prepared-input-state input)
      (or (and input-metadata-state (input-metadata-state input))
          (and (object? input) (object-instantiated? input) (object-precedence-ready? input)
               (not (object-protocol input))
          (let* ((id (.ref/cached input 'identity (lambda () #f)))
                 (entry (and (symbol? id) (hash-get prepared id))))
            (and entry (eq? input (linked-preparation-value entry))
                 (linked-preparation-metadata entry))))))
    (def (with-source-metadata entries inputs action (input-state prepared-input-state) (protect? #f) (fallback action))
      ;; Only native compiler metadata is passed by source/build. Callback,
      ;; observer, custom Context and realized-package routes keep fresh guards.
      (using ((entries : :list) (inputs : :list) (action : :procedure) (protect? : :boolean))
        (def closed?
        (and (not realization) input-metadata-state reader-read-only-current?
             (not (current-module-source-observer)) (owned-read-function-scope?)
             (object-construction-current?) paired-context-current? (paired-context-current?)
             (with-catch (lambda (_unsupported) #f)
               (lambda ()
                 (without-observation
                   (lambda ()
                     (and metadata-index
                          (.ref/cached metadata-index 'complete? (lambda () #f))
                          (= (hash-length publications)
                             (.ref/cached metadata-index 'count (lambda () -1)))
                          (module-source-measure-operation 'compiler-metadata-reader reader-read-only-current?)
                          (module-source-measure-operation 'compiler-metadata-inputs
                            (lambda ()
                              ;; The actual Graph constructor also owns inputs
                              ;; which were never Reader preparations. Consume
                              ;; its existing bound state, not a second origin
                              ;; registry or an object-supplied purity property.
                              (andmap (lambda (input)
                                (let (state (input-state input)) (and state (state)))) inputs)))
                          ;; Cold metadata may fill value caches, but must not
                          ;; invalidate a protected cache-miss record. Reuse the
                          ;; native issued DAG; do not reconstruct token bundles.
                          (let (roots (.ref/cached metadata-index 'roots (lambda () #f)))
                            (and roots
                              (module-source-measure-operation 'compiler-metadata-preflight
                                (lambda ()
                                  (let (misses
                                         (if protect?
                                           (.get metadata-index cache-miss-receivers)
                                           (metadata-cache-miss-receivers roots)))
                                    (and (not (ormap (lambda (entry) (table-ref misses entry #f)) entries))
                                         (not (ormap (lambda (input) (table-ref misses input #f)) inputs)))))))))))))))
      (module-source-measure-operation
        (if protect? (if closed? 'prepared-batch-closed 'prepared-batch-open)
          (if closed? 'compiler-source-shared 'compiler-source-independent))
        (lambda ()
          (cond
           ((not closed?) (fallback))
           ((not protect?) (call-with-module-source-read-cache action))
           (else
            (defvalues (_complete? rows roots) (metadata-topology))
            (def (frame-checkpoints!)
              (for-each (lambda (record)
                          (let (entry! (linked-publication-metadata-entry record))
                            (when entry! (entry!)))) rows)
              (for-each (lambda (record)
                          (let (tail! (linked-publication-metadata-tail record))
                            (when tail! (tail!)))) rows)
              #t)
            (def entered? #f)
            (with-catch
              (lambda (cause) (if entered? (raise cause) (fallback)))
              (lambda ()
                (module-source-measure-replay roots
                  (lambda ()
                    (set! entered? #t)
                    ;; Give this protected, callback-free frame its own key
                    ;; in the existing source query window. Independent frames
                    ;; must always run their own paired Reader/directory guard.
                    (let (frame (make-protected-source-frame roots
                                  (lambda () (source-current?))
                                  frame-checkpoints!))
                      (parameterize ((protected-preparations frame))
                        (call-with-module-source-read-cache action)))))))))))))
    (def (with-prepared-guards graph selection inputs checks input-state closed fallback)
      (using ((graph :~ object?) (inputs : :list) (checks : :list))
        (def (check-selected!) ((.ref graph 'admit-current)))
      (def (check-inputs!) (for-each (lambda (guard) (guard)) checks))
      ;; Verify the original linker-owned guard before permitting it in the
      ;; same fixed window. An override keeps the independent guard sequence.
      (def (original-guard?) => :boolean
        (if (and selection (eq? graph (linked-selection-graph selection))
                 (let (state (linked-selection-state selection))
                   (and state (object-construction-current?) (state)
                        (without-observation
                          (lambda ()
                            (eq? (linked-selection-guard selection)
                                 (.ref/cached graph 'admit-current (lambda () #f))))))))
          #t #f))
      (cond
       (closed
        (if (and (not (current-module-source-observer))
                 (owned-read-function-scope?) (original-guard?))
          (with-source-metadata (list graph) inputs
            (lambda ()
              (parameterize ((linked-configuration-guard (linked-selection-guard selection)))
                (closed (lambda () (check-selected!) (check-inputs!)))))
            input-state #t fallback)
          (fallback)))
       ((or (%slot-read-active?) (current-module-source-observer))
        (check-selected!)
        (module-source-measure-operation 'prepared-batch-observed check-inputs!))
       ((original-guard?)
        (with-source-metadata (list graph) inputs
          (lambda () (check-selected!) (check-inputs!)) input-state #t))
       (else
        (check-selected!)
        (with-source-metadata '() inputs check-inputs! input-state #t)))))
    (def (refuse-candidate-location!)
      (set! failed? #t)
      (error "stale module location generation" generation-value))
    ;; Package realization changes scope bindings, not the selected source
    ;; Graph. Preserve its identity and resolver result at this handoff; every
    ;; public use below still performs a fresh source/package boundary check.
    (when original-graph
      (hash-put! graphs (.ref context-value 'selected)
        (make-linked-selection (.ref original-graph 'selected-graph) #f #f)))
    ;; The existing table inserts each immutable publication once. A normal
    ;; POO slot indexes its topology; cardinality changes invalidate that slot,
    ;; never authenticate live sources. The shared table may grow via another
    ;; realization, so inspect its ACTUAL cardinality on every boundary.
    (def (metadata-cache-miss-receivers roots)
      (module-source-measure-operation 'metadata-cache-miss-receivers
        (lambda ()
          (let (receivers (make-table test: eq?))
            (replay-slot-reads! roots
              (lambda (receiver key)
                (when (and (pair? key) (eq? (car key) 'cache-miss))
                  (table-set! receivers receiver #t))))
            receivers))))
    (def metadata-index
      (and (object-construction-current?)
        (.o (:: index [])
          count: -1
          rows:
          (let (rows '())
            (hash-for-each (lambda (_id record) (set! rows (cons record rows))) publications)
            (reverse rows))
          complete?:
          (andmap (lambda (record)
                    (or (not (linked-publication-metadata-current record))
                        (and (linked-publication-metadata-entry record)
                             (linked-publication-metadata-tail record)
                             (pair? (linked-publication-metadata-roots record)))))
                  (.get index rows))
          roots:
          (module-source-measure-operation 'metadata-root-merge
            (lambda ()
              (merge-publication-root-segments (.get index rows)
                linked-publication-metadata-roots)))
          ;; Route only: a protected invocation still authenticates all
          ;; ORIGINAL reads, holds the receivers and rechecks on return.
          ;; Unprotected callers authenticate independently before proceeding.
          cache-miss-receivers: (metadata-cache-miss-receivers (.get index roots)))))
    (def (metadata-topology)
      ;; Private derived bookkeeping is not a semantic dependency of the
      ;; selected Graph. Its payload contains the SAME original issued reads;
      ;; fixed entry/tail checks below retain their original observation scope.
      (without-observation
        (lambda ()
          (def size (hash-length publications))
          (unless (= size (.get metadata-index count)) (.put! metadata-index 'count size))
          (values (.get metadata-index complete?) (.get metadata-index rows) (.get metadata-index roots)))))
    (def (check-publications!)
      (module-source-measure-operation 'publication-guard-sweep
        (lambda ()
          (hash-for-each
            (lambda (_id record)
              (let (guard (linked-publication-metadata-current record))
                (when guard (guard)))) publications))))
    (def (check-indexed-publications!)
      (defvalues (complete? rows roots)
        (module-source-measure-operation 'metadata-index metadata-topology))
      (if (not complete?) (check-publications!)
        (let ()
          (def entered? #f)
          (def (checkpoints!)
            (set! entered? #t)
            (for-each (lambda (record)
                        (let (entry! (linked-publication-metadata-entry record))
                          (when entry! (entry!)))) rows)
            (for-each (lambda (record)
                        (let (tail! (linked-publication-metadata-tail record))
                          (when tail! (tail!)))) rows))
          (def (replay!)
            (with-catch
              ;; Replay is read-only. Restore the original diagnostic without
              ;; turning a failed preflight into approval if its retry succeeds.
              (lambda (cause)
                (unless entered? (check-publications!))
                (raise cause))
              (lambda () (module-source-measure-replay roots checkpoints!))))
          ;; Establish all metadata BEFORE any checkpoint can mark a source
          ;; owner refused. Checkpoint failures then keep their original cause;
          ;; never rerun them under an already changed refusal flag.
          (let (frame (protected-preparations))
            (if (and frame (eq? roots (protected-source-frame-roots frame)))
              (module-source-measure-operation 'prepared-batch-checkpoint
                (lambda () (module-source-observe (protected-source-frame-checkpoints frame))))
              (replay!))))))
    (def (check-source-current!)
      (let (frame (protected-preparations))
        (unless (if frame
                    (module-source-observe (protected-source-frame-current? frame))
                    (source-current?))
          (set! failed? #t)
          (error "stale module scope generation" generation-value))))
    (def (check-publications-current!)
      ;; Pending and accepted records share this ONE existing index. Replaying
      ;; projected runtime evidence detects Contract/policy edits without
      ;; repeating classification or retaining discarded construction reads.
      ;; The existing pure query window permits native fixed checkpoints only.
      ;; Unknown contexts, changed constructors and observers keep the exact
      ;; original sequence. Every scope/Contract effect still has fresh guards.
      (if (and metadata-index paired-context-current? (paired-context-current?)
               (object-construction-current?) (not (current-module-source-observer))
               (owned-read-function-scope?))
        (check-indexed-publications!)
        (check-publications!)))
    (def (check-current!)
      (check-source-current!)
      (cond
       ((not realization) (check-publications-current!))
       (else
        (def owned
          (and package-source-inspector (package-source-inspector realization original-graph)))
        (if (if owned
                (module-source-window-preserved? owned)
                (begin
                  ;; The getter and callback may both replace selected bytes.
                  (call-with-module-source-callback
                    (lambda () ((.ref realization 'sources-current))))
                  #f))
          (check-publications-current!)
          (call-with-module-source-read-cache
            (lambda ()
              (check-source-current!)
              (check-publications-current!)))))))
    (def (current! (origin 'link-current))
      (using (origin : :symbol)
        (when failed? (error "module scope session was refused" generation-value))
      (module-source-measure-operation 'link-current
        (lambda ()
          (parameterize ((current-module-source-phase origin))
            (module-source-measure-operation (list 'link-current origin)
              (lambda ()
                (call-with-module-source-read-cache
                  ;; Each occurrence authenticates its original issued MOP graph.
                  ;; Only the nested filesystem observations may share bytes.
                  check-current!))))))
      (when (selection-tail) (set-box! (selection-tail) #f))))
    ;; A direct package projection may specialize its owner's scope. Select
    ;; only this owner's results; never borrow a consumer's dependency scope.
    ;; A package contributes POO overrides to the source-owned scope. It must
    ;; not replace the source declaration merely to inject realized values.
    (def (realized-scope owner baseline)
      (using ((owner : :symbol) (baseline :~ object?))
        (if (not realization) baseline
        (let (scopes
               (filter-map
                (lambda (request)
                  (and (.slot? request 'scope-owner)
                       (eq? owner (.ref request 'scope-owner))
                       (let (value (.ref (.ref realization 'packages) (.ref request 'identity)))
                         (and (.slot? value 'scope) (.ref value 'scope)))))
                (.ref original-graph 'external-packages)))
          (cond ((null? scopes) baseline)
                ((null? (cdr scopes)) (bind-package-scope baseline (car scopes)))
                (else (error "multiple realized scopes for one publication" owner)))))))
    (def (bind-exports scope baseline owner selection-value)
      (using ((scope :~ object?) (baseline :~ object?) (owner : :symbol) (selection-value :~ object?))
        (if (not (.slot? baseline 'admissions)) scope
        (let* ((declarations (.ref baseline 'admissions))
               (names (.all-slots declarations))
               ;; A config-shaped internal value is not a declared public
               ;; configuration interface. core.admissions owns that association.
               (scope (if (any (lambda (name)
                                 (equal? (.ref (.ref declarations name) 'export-path) '(config))) names)
                        (admit-module-configuration! scope baseline owner context-value)
                        scope))
               (bindings
                (filter-map
                 (lambda (name)
                   (let ((path (.ref (.ref declarations name) 'export-path)))
                     ;; Binding is an opt-in object protocol. No domain import,
                     ;; publication lookup or effect occurs while linking.
                     (and (= (length path) 1)
                       (let (value (.ref scope (car path)))
                         (and (object? value) (.slot? value '.bind-publication)
                              (cons (car path)
                                ((.ref value '.bind-publication)
                                 (lambda () (export-publication (list selection-value owner name)))
                                 owner name (and realization (.ref realization 'admit-current))))))))) names)))
          (if (null? bindings) scope (.+ scope (object<-alist bindings)))))))
    (def (eligible! id path (location-only? #f) (candidate-location? #f))
      (using ((id : :symbol) (path : :list) (location-only? : :boolean) (candidate-location? : :boolean))
        (def (entry! origin)
        (using (origin : :symbol)
          (if (not location-only?) (current! origin)
          ;; This factory-owned operation reads only parsed intent, runtime
          ;; metadata policy and directory observations. Prior publications are
          ;; NOT its dependencies. The reader checks their complete support
          ;; before the first opaque preparation/expansion callback.
          (begin
            (when failed? (error "module scope session was refused" generation-value))
            (parameterize ((current-module-source-phase origin))
              (unless (if (and candidate-location? candidate-location-current?)
                        (candidate-location-current? generation-value id)
                        (location-current? generation-value))
                (set! failed? #t)
                (error "stale module location generation" generation-value)))))))
      (entry! 'eligibility)
      (when (memq id (.ref context-value 'denied-modules))
        (error "required module disabled" (reverse (cons id path))
               (and (.slot? context-value 'init-source) (.ref context-value 'init-source))))
      (unless (memq id (.ref context-value 'module-ids))
        (unless (and (.slot? context-value 'eligible?)
                     ((.ref context-value 'eligible?) id))
          (error "module is outside selected source policy" (reverse (cons id path))))
        ;; Dynamic eligibility may run author code. Refuse a changed source
        ;; before reading its publication, not after initialization has run.
        (entry! 'eligibility-after-policy))))
    (def (publication-for id)
      ;; Only the runtime paired reader can execute this closed prefix. A custom
      ;; Context/reader keeps its full independent effect-boundary guards.
      (using (id : :symbol)
        (if (and candidate-read paired-context-current? location-current?
               (paired-context-current?) (module-publication-contract-current?)
               (yuanxu-module-source-ref-construction-current?)
               (not (hash-key? publications id)))
        (let* ((result
                (module-source-measure-operation 'candidate-read
                 (lambda () (candidate-read
                  (lambda ()
                    ;; A preceding OPEN fallback still closes before entering
                    ;; runtime execution. Closed private candidates have no
                    ;; published authority and need only operation support.
                    (when (and (selection-tail) (unbox (selection-tail)))
                      (current! 'candidate-after-open))
                    (eligible! id '() #t #t)
                    ((.ref context-value 'locate) id))
                  id context-value (lambda () (current! 'candidate-open))
                  (directory-candidate-guard generation-value id refuse-candidate-location!)))))
               (record (apply make-linked-publication result)))
          (unless (paired-context-current?)
            (set! failed? #t)
            (error "candidate Module Context changed" id))
          (hash-put! publications id record)
          record)
      (if (and paired-context-current? location-current? (paired-context-current?)
               (yuanxu-module-source-ref-construction-current?)
               (not (hash-key? publications id)))
        (publication/eligible id
          (lambda ()
            ;; Resume a tentative private dependency walk BEFORE another
            ;; directory/getter/import boundary. This full check and the
            ;; reader entry share only the existing CLOSED location window.
            (when (and (selection-tail) (unbox (selection-tail)))
              (current! 'publication-continuation-before-location))
            (eligible! id '() #t)))
        (begin (eligible! id '()) (publication/eligible id))))))
    (def (publication/eligible id (prefix #f))
      ;; Internal continuation of eligible!: callers below perform only private
      ;; hash lookups between admission and this lookup. No second source guard
      ;; is needed until a reader, validator or scope factory actually runs.
      (using (id : :symbol)
        (if (hash-key? publications id) (hash-ref publications id)
        (let* ((locate
                (lambda ()
                  (when prefix (prefix))
                  (let (source ((.ref context-value 'locate) id))
                    (unless (yuanxu-module-source-ref? source)
                      (error "module scope requires an admitted SourceRef" id source))
                    source)))
               (result (module-source-measure-operation 'publication-read
                      (lambda () (call-with-values
                       (lambda ()
                         (if prefix (read-located locate)
                           (let (source (locate))
                             (values source ((.ref context-value 'read-publication) source)
                               (if (.slot? context-value 'import-owners)
                                 ((.ref context-value 'import-owners) source) '())))))
                       list))))
               (source-value (car result))
               (publication-value (cadr result))
               (dependency-ids (caddr result))
               (evidence-value
                 (module-source-measure-operation 'publication-admission
                   (lambda ()
                     (admit-module-publication! source-value id publication-value context-value))))
               (checked-publication (.ref evidence-value 'candidate))
               (record (make-linked-publication source-value checked-publication
                                                evidence-value dependency-ids #f #f #f #f #f)))
          ;; Only the runtime paired selection can postpone this check across
          ;; a private symbol/hash walk. No POO getter or author callback is
          ;; allowed in that continuation. Context changes retain the full tail.
          (if (and dependency-ids prefix (selection-tail) (paired-context-current?))
            (set-box! (selection-tail) #t)
            (current! 'publication-admitted))
          (hash-put! publications id record)
          record))))
    (def (resolve-linked-selection roots)
      (using (roots : :list)
        (with-catch
       (lambda (exception) (set! failed? #t) (raise exception))
       (lambda ()
         (current! 'graph-before)
         (or (hash-get graphs roots)
             (let ()
               ;; These labels attribute checks without changing their identity.
               (def (graph-current!)
                 (current!
                   (case (current-module-source-phase)
                     ((build-entry) 'graph-current/build-entry)
                     ((build-current) 'graph-current/build-current)
                     ((build-finalize) 'graph-current/build-finalize)
                     ((build-external-before) 'graph-current/build-external-before)
                     ((build-external-after) 'graph-current/build-external-after)
                     ((build-admit-before) 'graph-current/build-admit-before)
                     ((build-admit-after) 'graph-current/build-admit-after)
                     ((configuration-current) 'graph-current/configuration-reader)
                     ((configuration-public) 'graph-current/configuration-public)
                     ((configuration-pre-bootstrap) 'graph-current/configuration-pre-bootstrap)
                     (else 'graph-current))))
               (def intact? (object-construction-current?))
               (def graph
                 (parameterize ((selection-tail (box #f)))
                   (select-module-graph
                     context-value roots
                     (lambda (id) (linked-publication-value (publication-for id)))
                     graph-current!
                     (lambda (id)
                       (linked-publication-dependencies (publication-for id)))
                     owner-record:
                     (and candidate-read paired-context-current?
                          (paired-context-current?)
                          (not (current-module-source-observer))
                          (lambda (id)
                            (def fresh? (not (hash-key? publications id)))
                            (def record (publication-for id))
                            (values (linked-publication-value record)
                                    (linked-publication-dependencies
                                      (if (and fresh? (linked-publication-closed-candidate? record))
                                        record (publication-for id)))))))))
               ;; Only private bookkeeping follows selection's final check.
               (def selection
                 (make-linked-selection graph graph-current!
                   (and intact? (object-construction-current?)
                        (module-source-object-policy (list graph)))))
               (hash-put! graphs roots selection)
               selection))))))
    (def (resolve-selection-graph roots)
      (using (roots : :list)
        (linked-selection-graph (resolve-linked-selection roots))))
    (def (selection-roots)
      (if (.slot? context-value 'loader-roots)
        (.ref context-value 'loader-roots)
        (.ref context-value 'selected)))
    (def (link id path graph)
      (using ((id : :symbol) (path :- :list) (graph :~ object?))
        (eligible! id path)
      (cond
       ((hash-key? active id) (error "module dependency cycle" (reverse (cons id path))))
       ((hash-key? cache id) (hash-ref cache id))
       (else
        (hash-put! active id #t)
        (dynamic-wind
         void
         (lambda ()
           (let* ((published (publication/eligible id))
                  (source-value (linked-publication-source published))
                  (publication-value (linked-publication-value published))
                  (publication-evidence-value (linked-publication-evidence published)))
             (let* ((baseline (.ref publication-value 'core))
                    (_imports
                     (for-each (lambda (owner) (link owner (cons id path) graph))
                               (linked-publication-dependencies published)))
                    (construction-checks '())
                    (retain-construction!
                     (lambda (check!) (set! construction-checks (cons check! construction-checks))))
                    (feature-stage
                     (lambda (name feature action)
                       (observe-supported-link-stage (list name id feature) action current!
                         retain-construction!)))
                    (feature-check-stage
                     (lambda (name feature action)
                       ;; The invoking admission owns candidate reads. Never
                       ;; enroll a consumer's candidate into provider support.
                       (observe-link-stage (list name id feature) action current!)))
                    (feature-index (.ref graph 'features-by-owner))
                    (features (if (.slot? feature-index id) (.ref feature-index id) '()))
                    (unbound-scope
                     (observe-supported-link-stage (list 'scope-factory id)
                       (lambda () (realized-scope id (.ref baseline 'exports)))
                       current!
                       retain-construction!))
                    (feature-result
                     (call-with-values
                       (lambda () (compose-module-features unbound-scope features feature-stage))
                       cons))
                    (composed-scope (car feature-result))
                    (feature-contracts (cdr feature-result))
                    (effective-scope-contract
                     (module-feature-scope-contract (.ref baseline 'scope-contract)
                       feature-contracts context-value feature-check-stage id))
                    (scope-value
                     (if (.slot? baseline 'admissions)
                       (observe-link-stage (list 'scope-publication-binding id)
                         (lambda () (bind-exports composed-scope baseline id selection-value))
                         current!)
                       composed-scope))
                    (scope-evidence-value
                     (let (admit (lambda ()
                                  (admit-module-value! effective-scope-contract scope-value context-value)))
                       (if (null? feature-contracts)
                         (observe-link-stage (list 'scope-admission id) admit current!)
                         (observe-supported-link-stage (list 'scope-admission id) admit current!
                           retain-construction!))))
                    (_feature-tail
                     (unless (null? features)
                       (for-each (lambda (check!) (check!)) (reverse construction-checks))))
                    (assembly-closed?
                     ;; The post-Contract guard has already run. The record
                     ;; below reads only prepared evidence on the stock route.
                     (and (null? features) (null? feature-contracts)
                          (not realization) (not (current-module-source-observer))
                          paired-context-current? reader-read-only-current?
                          (slot-read-observers-compatible? (list void))
                          (object-construction-current?)
                          (without-observation
                            (lambda ()
                              (with-catch (lambda (_) #f)
                                (lambda ()
                                  (and (paired-context-current?)
                                       (reader-read-only-current?)
                                       (object-construction-current?)
                                       (object-precedence-ready? scope-evidence-value)
                                       (not (object-protocol scope-evidence-value))
                                       (object-prepared-read? scope-evidence-value 'candidate))))))))
                    (record
                     (let ((admit-construction-current
                            (lambda ()
                              (current! 'scope-construction-current-before)
                              (for-each (lambda (check!) (check!)) (reverse construction-checks))
                              (current! 'scope-construction-current-after)))
                           (identity id) (generation generation-value) (source source-value)
                           (publication publication-value) (publication-evidence publication-evidence-value)
                           (scope (.ref scope-evidence-value 'candidate))
                           (scope-contract effective-scope-contract)
                           (scope-evidence scope-evidence-value))
                       (.o identity generation source publication publication-evidence
                           scope scope-contract scope-evidence
                           admit-construction-current))))
               (unless assembly-closed? (current! 'scope-linked))
               (hash-put! cache id record)
               record)))
         (lambda () (hash-remove! active id)))))))
    (def (resolve id)
      (using (id : :symbol)
        (with-catch
       (lambda (exception) (set! failed? #t) (raise exception))
       (lambda ()
         (def roots (.ref context-value 'selected))
         (def selected (hash-get graphs roots))
         (def cached-loader-roots
           (and (positive? (hash-length graphs))
                (without-observation
                  (lambda ()
                    (and (.slot? context-value 'loader-roots)
                         (.ref/cached context-value 'loader-roots))))))
         (def selected-by-loader
           (and cached-loader-roots
                (not (equal? cached-loader-roots roots))
                (hash-get graphs cached-loader-roots)))
         (def graph
           (cond
            ((and selected (memq id roots)) (linked-selection-graph selected))
            ((and selected-by-loader (memq id cached-loader-roots))
             (linked-selection-graph selected-by-loader))
            ((and (.slot? context-value 'feature-roots)
                  (or (.slot? context-value 'compiled-leaves)
                      (and (not realization) candidate-read paired-context-current?
                           (paired-context-current?) (object-construction-current?)
                           (not (current-module-source-observer)) (owned-read-function-scope?))))
             ;; The same resolver checks all signed Feature decisions and their
             ;; Core requirements, plus the requested owner's closure.
             (let (feature-roots (.ref context-value 'feature-roots))
               (resolve-selection-graph
                 (if (memq id feature-roots) feature-roots (cons id feature-roots)))))
            (else
             (resolve-selection-graph (if (memq id roots) roots (append roots (list id)))))))
         (link id '() graph)))))
    (def (prepare id)
      (using (id : :symbol)
        (def (run-prepare)
          (eligible! id '())
          (let (value
                (if (hash-key? prepared id) (linked-preparation-value (hash-ref prepared id))
                  (let* ((published (publication/eligible id))
                         (source-value (linked-publication-source published))
                         (base (if (.slot? context-value 'publication-preparation)
                                 ((.ref context-value 'publication-preparation) source-value)
                                 (yuanxu-prepare-module-publication source-value)))
                         (base-state (and input-metadata-state
                                          (input-metadata-state base (yuanxu-module-source-ref-value source-value))))
                         (related (if (.slot? context-value 'publication-preparation)
                                    (.ref base 'source-dependencies)
                                    (if (.slot? context-value 'publication-inputs)
                                      ((.ref context-value 'publication-inputs) source-value) '())))
                         (construction-intact? (object-construction-current?))
                         (value (.+ base
                                    (.o (generation := generation-value)
                                        (source-dependencies := related)
                                        (admit-current :=
                                          (lambda ()
                                            (call-with-module-source-read-cache
                                              (lambda ()
                                                (current! 'prepared-input-before)
                                                ((.ref base 'admit-current))
                                                (current! 'prepared-input-after)))))))))
                    (unless (eq? id (.ref value 'identity))
                      (error "prepared publication source owner mismatch" id value))
                    (hash-put! prepared id
                      (make-linked-preparation value
                        (and construction-intact? (object-construction-current?) base-state
                          (let (metadata (module-source-object-policy (list value)))
                            (lambda () (and (metadata) (base-state))))))) value)))
            ;; Preparation is finished. These are adjacent source-only guards;
            ;; do not extend this scope over publication reading or admission.
            (call-with-module-source-read-cache
              (lambda ()
                ((.ref value 'admit-current))
                (current! 'prepared-after)))
            value))
        (with-catch
          (lambda (exception) (set! failed? #t) (raise exception))
          (lambda ()
            (if (and (hash-key? publications id)
                     (not (current-module-source-observer))
                     (not (%slot-read-active?))
                     (module-source-style-policy-current?))
              (with-source-metadata '() '() run-prepare prepared-input-state #t run-prepare)
              (run-prepare))))))
    ;; Slot caching belongs to this immutable generation. Consumers must call
    ;; admit-current before publishing/using a Graph; cached slots are not live IO.
    (def (build-selected graph selection)
      (using (graph :~ object?)
        (let (run
              (lambda ()
                (build-graph-producer
                  (list graph prepare with-source-metadata prepared-input-state
                    (make-linked-prepared-guards graph
                      (cut with-prepared-guards graph selection <> <> <> <> <>))))))
          (if role-prelude-resolver
            (parameterize ((current-yuanxu-role-preludes role-prelude-resolver))
              (run))
            (run)))))
    (def (module-leaf id)
      (using (id : :symbol)
        (or (hash-get leaves id)
          (let (leaf (make-module-leaf id))
            (hash-put! leaves id leaf)
            leaf))))
    (def (module-owner-test-source id)
      (using (id : :symbol)
        (or (hash-get test-sources id)
          (let (source (module-test-source (list selection-value id)))
            (hash-put! test-sources id source)
            source))))
    (def (make-module-leaf id)
      (using (id : :symbol)
        (def compiled? (.slot? context-value 'compiled-leaves))
      (def descriptor (and compiled? (.ref (.ref context-value 'compiled-leaves) id)))
      (def source (and (not compiled?) ((.ref context-value 'locate) id)))
      (def metadata (and source (yuanxu-module-source-ref-metadata source)))
      (def root (and metadata (or (assq 'module-root metadata)
                                  (assq 'module-tree-root metadata))))
      (def publication (delay (linked-publication-value (publication-for id))))
      (def build?
        (if compiled?
          (and (.slot? descriptor 'build-spec?) (.ref descriptor 'build-spec?))
          (and root (eq? (module-source-type (path-expand "build.ss" (cdr root))) 'regular)
               (.slot? (force publication) '__std-make-spec))))
      (def test?
        (if compiled?
          (and (.slot? descriptor 'test-spec?) (.ref descriptor 'test-spec?))
          (and root (module-source-type (path-expand "tests" (cdr root))))))
      (def reserved '(__std-make-spec __std-test))
      (def (delegate)
        (fallback-to
          (lambda ()
            ;; Module resolution runs native/source initializers that construct
            ;; and revise their own objects (e.g. CLOS .defgeneric + .defmethod).
            ;; Confine resolution reads like compiled-role.ss; keep the returned
            ;; scope and delegated slot reads in fallback-to's dependency scope.
            (def scope
              (without-observation
                (lambda () (.ref (or (hash-get cache id) (resolve id)) 'scope))))
            (for-each (lambda (slot)
                        (when (.slot? scope slot)
                          (error "reserved module leaf slot in business scope" id slot)))
                      reserved)
            scope)
          reserved: reserved))
      (if (not (or build? test?))
        (.ref (or (hash-get cache id) (resolve id)) 'scope)
        (.mix
          slots:
          (append
            (if build?
              (list (cons '__std-make-spec
                      ($thunk-slot-spec
                        (lambda ()
                          (when compiled? (error "Module Make spec requires live source" id))
                          (call-with-build-input-path #f
                            (lambda ()
                              (current! 'leaf-build-before)
                              (begin0
                                (parameterize ((current-module-build-phase? #t))
                                  (.ref (force publication) '__std-make-spec))
                                (current! 'leaf-build-after)))))))) '())
            (if test?
              (list (cons '__std-test
                      ($thunk-slot-spec
                        (lambda ()
                          (when compiled? (error "Module tests require live source" id))
                          (def tests (module-owner-test-source id))
                          ((.ref tests 'admit-current))
                          (.ref tests 'spec))))) '()))
          (delegate)))))
    (def selection-value
      (.o self: result generation: generation-value
        context: context-value
        sources-current: current!
        package-current: (and realization (.ref realization 'admit-current))
        admit-current:
        (lambda ()
          (current!)
          ;; Without package admission there is no effect between these checks.
          (when realization
            ((.ref realization 'admit-current))
            (current!)))
        prepare-publication: prepare
        .module-test-source: module-owner-test-source
        .selected-record:
        (lambda (owner)
          ;; Private Graph/member lookups precede link's fresh eligibility
          ;; guard. New roots still require the resolver's full admission.
          (let* ((roots (selection-roots))
                 (graph (linked-selection-graph
                          (or (hash-get graphs roots) (resolve-linked-selection roots)))))
            (unless (memq owner (.ref graph 'module-order))
              (error "admission owner is outside selected Graph" owner))
            (link owner '() graph)))
        .with-packages:
        (lambda (package-result)
          (unless (eq? (.ref package-result 'build-graph) build-graph)
            (error "realized packages belong to a different selected Graph"))
          (observe-link-stage 'package-handoff
            (lambda () ((.ref package-result 'admit-current))))
          ;; Realization changes dependency scopes, never the selected source
          ;; publication identities already retained by the build Graph.
          (link-module-context context-value package-result build-graph module-view
                               publications prepared))
        modules:
        (let (resolve-scope
               (lambda (id)
                 (if module-view
                   (module-view id (lambda () (.ref (resolve id) 'scope)))
                   (module-leaf id))))
          (or (and (.slot? context-value 'namespace)
                   ((.ref context-value 'namespace) resolve-scope))
              (scope-tree (map (lambda (id) (cons (module-id-parts id) id))
                               (.ref context-value 'selected)) resolve-scope)))
        ;; Aggregate graph demand includes the auto catalog. Individual
        ;; namespace reads still admit only their requested closure.
        build-graph:
        (or original-graph
            (let (graph selected-graph)
              (without-observation
                (lambda ()
                  (build-selected graph init-selection)))))
        selected-graph:
        (let (selection (resolve-linked-selection (selection-roots)))
          (set! init-selection selection)
          (linked-selection-graph selection))
        activation-receipts:
        (.ref selected-graph 'activation-receipts)
        convergence:
        (graph-convergence-runner (list selected-graph))
        .converge-profiles:
        (lambda (global-profiles: (gp #f) module-profiles: (mp #f))
          (graph-convergence-runner
           (list selected-graph global-profile-registry: gp module-profile-registry: mp)))
        .apply-runtime-overlay:
        (lambda (assembly-result runtime-slot-updates)
          (graph-runtime-overlay-runner (list selected-graph assembly-result runtime-slot-updates)))
        selected-records:
        (let* ((roots (selection-roots)) (graph (resolve-selection-graph roots)))
          (map (lambda (id) (link id '() graph)) roots))
        dependency-order:
        (.ref (resolve-selection-graph (selection-roots)) 'module-order)))
    selection-value))
