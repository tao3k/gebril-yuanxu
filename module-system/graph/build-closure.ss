;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; V2 POO Declarative Build-Spec Graph & SMP Wavefront Closure Projector.
;;; Composes `epoch/` (stat-stamp freshness + persistent unit/spec cache + SMP
;;; lexical wavefront) with `units/` (POO Prototypes + MOP multi-dispatch) to
;;; project `std-make-spec` directly without temp wrapper files or unnecessary
;;; runtime evaluation of module `types.ss`/`objects.ss`/`interface.ss`.
;;; Returns `#f` for any non-declarative or dynamic construct so callers fall
;;; back seamlessly to the full runtime evaluation pipeline.
(import (runtime: :clan/poo/object)
        (only-in :std/list/list filter filter-map find foldl foldr delete-duplicates/hash)
        (only-in :std/string/path path-absolute? path-default-extension)
        (only-in :tao3k/yuanxu/module-system/epoch/cache
                 epoch-now-seconds capture-raw-file-stamp capture-raw-dir-stamp
                 raw-stamp-current?
                 epoch-load-unit-index epoch-store-unit-index! epoch-store-build-spec!
                 epoch-load-ssi-macro-cache epoch-store-ssi-macro-cache!)
        (only-in :tao3k/yuanxu/module-system/epoch/objects
                 make-source-epoch epoch-watch-file! epoch-watch-dir!
                 epoch-watch-absent! epoch-stamps-vector
                 epoch-store-read epoch-store-write! epoch-store-gc!)
        (only-in :tao3k/yuanxu/module-system/epoch/scanner
                 module-source-unit? module-source-unit-path
                 module-source-unit-identity module-source-unit-deps
                 module-source-unit-unknown-heads module-source-unit-local-import-macro?
                 module-source-unit-dynamic-import? module-source-unit-reexports-imports?
                 epoch-scan-units-batch!)
        (only-in :tao3k/yuanxu/module-system/units/objects
                 make-module-unit make-feature-unit unit-inspect unit-project)
        (only-in :tao3k/yuanxu/module-system/units/func
                 read-source-datums-fast)
        (only-in :tao3k/yuanxu/module-system/source/init
                 module-init-intent module-init-source-root module-interface-declaration?
                 module-interface-tags)
        (only-in :tao3k/yuanxu/module-system/source/observations
                 module-source-name? module-source-type current-module-source-observer
                 module-source-measure-operation)
        (only-in :tao3k/yuanxu/module-system/source/preparation
                 module-source-package-info build-target-name)
        (only-in :tao3k/yuanxu/module-system/building/source-package
                 package-prelude-identity package-build-script-path)
        (only-in :tao3k/yuanxu/module-system/building/program-products
                 make-target? resolve-make-target-inputs)
        (only-in :tao3k/yuanxu/module-system/graph/funs module-closure)
        (only-in :gerbil/expander
                 core-import-module core-resolve-library-module-path
                 module-context? module-context-export module-export?
                 module-export-name module-export-phi module-export-key
                 expander-context-table syntax-binding? import-binding?))
(export yuanxu-v2-project-build-spec)

;; Match exact or dotted-prefix mount selectors identically to `directory.ss`.
(def (mount-matches-selector? (mount : :symbol) (selector : :symbol)) => :boolean
  (if (eq? mount selector) #t
    (let ((m (symbol->string mount))
          (s (symbol->string selector)))
      (if (string-prefix? (string-append s ".") m) #t #f))))

(def (source-parts (id : :symbol))
  (let ((parts (string-split (symbol->string id) #\/)))
    (unless (and (pair? parts) (andmap module-source-name? parts))
      (error "invalid module directory identity" id))
    parts))

(def (confined-source-path (root : :string) (relative : :string))
  (unless (and (string? relative) (not (path-absolute? relative))
               (andmap module-source-name? (string-split relative #\/)))
    (error "build contribution must name an owner-relative source" root relative))
  (let walk ((dir root) (parts (string-split (path-default-extension relative ".ss") #\/)))
    (let* ((p (path-expand (car parts) dir))
           (kind (module-source-type p)))
      (unless (eq? kind (if (pair? (cdr parts)) 'directory 'regular))
        (error "build source is missing, non-regular or a symlink" p))
      (if (pair? (cdr parts)) (walk p (cdr parts)) (path-normalize p)))))

;; Discover all subdirectories with declarative module `interface.ss` under `root-dir`
;; for `mode: auto` windows, watching all directory stamps and rejecting symlinks.
(def (discover-auto-modules (root-dir : :string) (epoch :~ object?))
  (def norm-root (path-strip-trailing-directory-separator (path-normalize root-dir)))
  (def found '())
  (def (walk dir rel-parts)
    (when (epoch-watch-dir! epoch dir)
      (let* ((names (list-sort string<? (directory-files dir)))
             (children '()))
        (for-each
          (lambda (name)
            (let* ((p (path-expand name dir))
                   (k (module-source-type p)))
              (when (eq? k 'symbolic-link)
                (error "symlink in module source tree" dir name))
              (when (and (eq? k 'directory) (module-source-name? name)
                         (not (string=? name "features"))
                         (not (string=? name "tests")))
                (set! children (cons name children)))))
          names)
        (let ((kids (reverse children)))
          (unless (= (length kids) (length (delete-duplicates/hash (map string-downcase kids))))
            (error "case-colliding module directories" dir kids))
          (if (and (pair? rel-parts) (member "interface.ss" names))
            (let* ((iface (path-normalize (path-expand "interface.ss" dir)))
                   (st (capture-raw-file-stamp iface)))
              (when st
                (epoch-watch-file! epoch iface st)
                (let ((text (call-with-input-file iface (lambda (p) (read-line p #f)))))
                  (when (and (string? text) (module-interface-declaration? iface text))
                    (let ((id (string->symbol (string-join (reverse rel-parts) "/"))))
                      (set! found (cons (cons id dir) found)))))))
            (for-each
              (lambda (child)
                (walk (path-expand child dir) (cons child rel-parts)))
              kids))))))
  (walk norm-root '())
  (reverse found))

;; Verify exact BuildSpecContract invariants (target validity, no duplicate
;; source files, no duplicate executable binaries) without importing the heavy
;; legacy `source/build` -> `source/link` -> `source/directory` graph.
(def (verify-build-spec-rows! (spec : :list))
  (let ((seen (make-hash-table)))
    (for-each
      (lambda (target)
        (unless (make-target? target)
          (error "invalid std/make build target" target))
        (let* ((kind (if (string? target) gxc: (car target)))
               (name (if (string? target) target (cadr target)))
               (src-key (list 'source (path-default-extension name ".ss"))))
          (when (hash-key? seen src-key)
            (error "duplicate std/make build target" src-key (hash-ref seen src-key) target))
          (hash-put! seen src-key target)
          (when (eq? kind exe:)
            (let ((bin-key (list 'binary (pgetq bin: (cddr target) (path-strip-directory name)))))
              (when (hash-key? seen bin-key)
                (error "duplicate std/make binary target" bin-key (hash-ref seen bin-key) target))
              (hash-put! seen bin-key target)))))
      spec)))

;; Fast foreign macro-risk check for external `:pkg/mod` imports backed by:
;;   1. Pure syntactic pre-filter on `only-in` / `prefix-in` (avoids loading
;;      foreign `.ssi` files when none of the bound names can match `unknown-heads`).
;;   2. Persistent stat-validated `.ssi` macro cache on disk.
(def (foreign-import-macro-risk? ssi-cache ssi-disk-cache ssi-dirty-box now dep unknown-heads)
  (let ((target (vector-ref dep 0))
        (kind (vector-ref dep 1))
        (bindings (vector-ref dep 2)))
    (and (symbol? target)
         (pair? unknown-heads)
         ;; Sound syntactic pre-filter: if `only-in` binds no name in `unknown-heads`,
         ;; or `prefix-in` has no matching prefixed head, skip `.ssi` load completely!
         (case kind
           ((only)
            (ormap (lambda (p) (memq (car p) unknown-heads)) bindings))
           ((prefix)
            (ormap (lambda (h) (string-prefix? bindings (symbol->string h))) unknown-heads))
           (else #t))
         (let ((macros
                (if (hash-key? ssi-cache target)
                  (hash-ref ssi-cache target)
                  (let* ((resolved (with-catch (lambda (_) #f)
                                     (lambda () (core-resolve-library-module-path target))))
                         (disk-row (and (string? resolved) (hash-get ssi-disk-cache target)))
                         (cached-hit
                          (and disk-row
                               (equal? (vector-ref disk-row 1) resolved)
                               (raw-stamp-current?
                                 (vector 'file resolved
                                         (vector-ref disk-row 2)
                                         (vector-ref disk-row 3)
                                         (vector-ref disk-row 4)
                                         (vector-ref disk-row 5)
                                         (vector-ref disk-row 6))
                                 now)
                               (vector-ref disk-row 7))))
                    (if cached-hit
                      (begin
                        (hash-put! ssi-cache target cached-hit)
                        cached-hit)
                      (let ((m (with-catch (lambda (_) 'unknown)
                                 (lambda ()
                                   (let ((ctx (core-import-module target)))
                                     (if (not (module-context? ctx))
                                       'unknown
                                       (let ((tbl (expander-context-table ctx))
                                             (res '()))
                                         (for-each
                                           (lambda (ex)
                                             (when (and (module-export? ex) (fx= (module-export-phi ex) 0))
                                               (let* ((key (module-export-key ex))
                                                      (bind (and tbl (hash-get tbl key))))
                                                 (when (or (syntax-binding? bind) (import-binding? bind))
                                                   (set! res (cons (module-export-name ex) res))))))
                                           (module-context-export ctx))
                                         res)))))))
                        (hash-put! ssi-cache target m)
                        (when (and (list? m) (string? resolved))
                          (let ((st (capture-raw-file-stamp resolved)))
                            (when st
                              (hash-put! ssi-disk-cache target
                                (vector target resolved
                                        (vector-ref st 2) (vector-ref st 3) (vector-ref st 4)
                                        (vector-ref st 5) (vector-ref st 6) m))
                              (set-box! ssi-dirty-box #t))))
                        m))))))
           (cond
            ((eq? macros 'unknown) #t)
            ((null? macros) #f)
            (else
             (let ((exposed
                    (case kind
                      ((all) macros)
                      ((only)
                       (filter-map (lambda (p) (and (memq (cdr p) macros) (car p))) bindings))
                      ((except)
                       (filter (lambda (m) (not (memq m bindings))) macros))
                      ((prefix)
                       (map (lambda (m) (string->symbol (string-append bindings (symbol->string m)))) macros))
                      ((rename)
                       (map (lambda (m)
                              (let ((hit (find (lambda (p) (eq? (cdr p) m)) bindings)))
                                (if hit (car hit) m)))
                            macros))
                      (else macros))))
               (ormap (lambda (h) (memq h exposed)) unknown-heads))))))))

;; Project a `std-make-spec` declaratively using V2 POO `epoch/` + `units/` MOP
;; + SMP parallel wavefront scanning.
;; Returns `(.o (spec := ...) (identities := ...) (foreign? := #f) (stamps := ...))`
;; OR `#f` if any non-declarative construct requires the full runtime pipeline.
(def (yuanxu-v2-project-build-spec (init-file : :string) declaration command (retained : :list) command-datum)
  (let/cc bail
    (when (current-module-source-observer) (bail #f))
    (def epoch (make-source-epoch))
    (def now (.ref epoch 'now))
    (def init-norm (path-normalize init-file))
    (def root (path-strip-trailing-directory-separator (path-normalize (path-directory init-norm))))
    (unless (epoch-watch-file! epoch init-norm) (bail #f))
    ;; Authenticate init.ss declaration matches the imported form.
    (let* ((init-forms (read-source-datums-fast init-norm))
           (declared (filter (lambda (f) (and (pair? f) (eq? (car f) 'yuanxu!))) init-forms)))
      (unless (equal? declared (list declaration))
        (error "imported init declaration differs from its source; use a fresh source context")))
    ;; Verify package root metadata (`gerbil.pkg`) and root `build.ss` if present.
    (def pkg-info (module-source-package-info root))
    (unless pkg-info (bail #f))
    (def pkg-root (path-strip-trailing-directory-separator (path-normalize (car pkg-info))))
    (unless (equal? pkg-root root) (bail #f)) ; nested subpackage -> fallback
    (def pkg-sym (pgetq package: (cadr pkg-info) #f))
    (unless (symbol? pkg-sym) (bail #f))
    (def pkg-prefix (symbol->string pkg-sym))
    (def identity-prefix (string-append pkg-prefix "/"))
    (def language (package-prelude-identity root))
    (let ((gpkg (path-normalize (path-expand "gerbil.pkg" root))))
      (unless (epoch-watch-file! epoch gpkg) (bail #f)))
    (let* ((bscript (package-build-script-path root))
           (bkind (module-source-type bscript)))
      (when (and bkind (not (eq? bkind 'regular)))
        (error "package build script must be a regular source" bscript))
      (if bkind
        (epoch-watch-file! epoch bscript)
        (epoch-watch-absent! epoch bscript)))
    ;; Parse yuanxu! intent.
    (def intent (module-init-intent (list declaration) init-norm))
    (def windows (if (.slot? intent 'windows) (.ref intent 'windows) #f))
    ;; Bail on imported cross-package `ModuleSource` windows (non-string root).
    (when windows
      (for-each (lambda (w) (unless (string? (.ref w 'root)) (bail #f))) windows))
    (when (and (not windows) (not (string? (.ref intent 'root)))) (bail #f))
    ;; Bail on full-package builds that declare test-layout enforcement (keeps
    ;; `test-layout-admitter` authority intact).
    (when (not command)
      (let ((ws (or windows (list intent))))
        (when (ormap (lambda (w) (and (.slot? w 'test-layout-declared?)
                                      (.ref w 'test-layout-declared?)))
                     ws)
          (bail #f))))
    ;; Resolve window roots & decisions.
    (def (window-root-path w)
      (let ((cfg (.ref w 'root)))
        (if (and (not windows) (not (.ref w 'root-explicit?))
                 (string=? cfg "modules")
                 (string=? (path-strip-directory root) "modules"))
          root
          (path-strip-trailing-directory-separator
            (path-normalize (module-init-source-root w init-norm))))))
    (def (window-key w local-id)
      (if (and windows w (.ref w 'mount))
        (string->symbol (string-append (symbol->string (.ref w 'mount)) "/" (symbol->string local-id)))
        local-id))
    (def (named-window mount)
      (and windows (find (lambda (w) (eq? (.ref w 'mount) mount)) windows)))
    ;; Build indices of declared decisions and auto-discovered modules ONLY for
    ;; windows we need (keeping excluded mounts completely cold!).
    (def exclude? (and command (.slot? command 'exclude?) (.ref command 'exclude?)))
    (def raw-mounts (if command (.ref command 'mounts) '()))
    (def raw-modules (if command (.ref command 'modules) '()))
    (def matched-windows
      (if command
        (delete-duplicates/hash
          (foldr append '()
            (map (lambda (sel)
                   (let ((ms (if windows
                               (filter (lambda (w)
                                         (let ((m (.ref w 'mount)))
                                           (and (symbol? m) (mount-matches-selector? m sel))))
                                       windows)
                               '())))
                     (unless (pair? ms) (error "unknown build mount" sel))
                     ms))
                 (delete-duplicates/hash raw-mounts))))
        '()))
    ;; Index decisions across all windows (pure metadata, zero filesystem I/O).
    (def all-decisions (.ref intent 'decisions))
    (def decision-by-key (make-hash-table-eq))
    (def denied-by-key (make-hash-table-eq))
    (def selected-by-key (make-hash-table-eq))
    (def window-by-key (make-hash-table-eq))
    (def window-explicit-order (make-hash-table-eq))
    (def dir-by-key (make-hash-table-eq))
    (def key-by-dir (make-hash-table))
    (for-each
      (lambda (row)
        (let* ((w (and windows (named-window (.ref row 'window))))
               (local-id (.ref row 'identity))
               (key (window-key w local-id))
               (declared-src (.ref row 'source-root))
               (wroot (window-root-path (or w intent)))
               (mdir (path-strip-trailing-directory-separator
                       (path-normalize
                         (if declared-src
                           (path-expand declared-src root)
                           (foldl (lambda (p d) (path-expand p d)) wroot (source-parts local-id)))))))
          (hash-put! decision-by-key key row)
          (hash-put! window-by-key key (or w intent))
          (hash-put! dir-by-key key mdir)
          (hash-put! key-by-dir mdir key)
          (if (.ref row 'disabled?)
            (hash-put! denied-by-key key #t)
            (begin
              (hash-put! selected-by-key key #t)
              (when w
                (hash-put! window-explicit-order w
                  (cons key (hash-ref window-explicit-order w '()))))))))
      all-decisions)
    (def auto-cache (make-hash-table-eq))
    (def (auto-owners-for w)
      (if (hash-key? auto-cache w)
        (hash-ref auto-cache w)
        (let ((res
               (if (not (eq? (.ref w 'mode) 'auto))
                 '()
                 (let ((discovered (discover-auto-modules (window-root-path w) epoch)))
                   (filter-map
                     (lambda (pair)
                       (let* ((local-id (car pair))
                              (mdir (cdr pair))
                              (key (window-key w local-id)))
                         (and (not (hash-key? denied-by-key key))
                              (begin
                                (hash-put! window-by-key key w)
                                (hash-put! dir-by-key key mdir)
                                (hash-put! key-by-dir mdir key)
                                (hash-put! selected-by-key key #t)
                                key))))
                     discovered)))))
          (hash-put! auto-cache w res)
          res)))
    (def (window-roots w)
      (let* ((exp (reverse (hash-ref window-explicit-order w '())))
             (auto (auto-owners-for w)))
        (delete-duplicates/hash (append exp auto) from-end?: #t)))
    (def (resolve-explicit-module-id id)
      (unless (symbol? id) (error "invalid module build target" id))
      (cond
       ((hash-key? selected-by-key id) id)
       ((and windows
             (let ((parts (source-parts id)))
               (and (pair? (cdr parts))
                    (let ((w (named-window (string->symbol (car parts)))))
                      (and w (eq? (.ref w 'mode) 'auto)
                           (begin (auto-owners-for w) (hash-key? selected-by-key id)))))))
        id)
       ((and windows
             (let ((parts (source-parts id)))
               (not (and (pair? (cdr parts)) (named-window (string->symbol (car parts)))))))
        ;; Unqualified module ID under multi-window init: delegate to full
        ;; directory resolver for unique-owner resolution / ambiguity error.
        (bail #f))
       ((and (not windows) (eq? (.ref intent 'mode) 'auto)
             (begin (auto-owners-for intent) (hash-key? selected-by-key id)))
        id)
       (else (error "module is outside selected build scope" id))))
    ;; Compute root module keys for this command (identical order to `directory.ss`).
    (def root-keys
      (cond
       ((not command)
        (if windows
          (delete-duplicates/hash (foldr append '() (map window-roots windows)) from-end?: #t)
          (window-roots intent)))
       (exclude?
        (let* ((kept-windows (if windows
                               (filter (lambda (w) (not (memq w matched-windows))) windows)
                               (list intent)))
               (kept-roots (delete-duplicates/hash
                             (foldr append '() (map window-roots kept-windows))
                             from-end?: #t))
               (excluded-ids (map resolve-explicit-module-id raw-modules)))
          (for-each
            (lambda (id)
              (unless (memq id kept-roots)
                (error "module is outside selected build scope" id)))
            excluded-ids)
          (filter (lambda (id) (not (memq id excluded-ids))) kept-roots)))
       (else
        (let* ((explicit-ids (map resolve-explicit-module-id raw-modules))
               (mount-ids
                (foldr append '()
                  (map (lambda (w)
                         (let ((rs (window-roots w)))
                           (unless (pair? rs)
                             (error "build mount has no selected modules" (.ref w 'mount)))
                           rs))
                       matched-windows))))
          (delete-duplicates/hash (append explicit-ids mount-ids))))))
    ;; Notice: if a window uses `:profiles (...)` with profile-tag filtering or
    ;; profile convergence affecting build targets, inspect whether any active
    ;; window has `profile` slot (directory profile filter). Global `:profiles`
    ;; on a window only affect runtime profile convergence, not `std-make-spec`.
    (when (let ((ws (or windows (list intent))))
            (ormap (lambda (w) (and (.slot? w 'profile) (.ref w 'profile))) ws))
      (bail #f))
    ;; Prepare per-package SourceUnit index & scan caches.
    (def unit-index (epoch-load-unit-index root))
    (def index-dirty-box (box #f))
    (def scan-memo (make-hash-table))
    (def prelude-cache (make-hash-table-eq))
    (def dir-pkg-cache (make-hash-table))
    (def ssi-cache (make-hash-table-eq))
    (def ssi-disk-cache (epoch-load-ssi-macro-cache))
    (def ssi-dirty-box (box #f))
    (def colon-path-memo (make-hash-table-eq))
    (def dep-paths-memo (make-hash-table))
    (def +missing-colon+ (gensym 'missing-colon))
    ;; Map local colon symbol `:pkg/rel` -> canonical `.ss` path inside `root` (memoized!).
    (def (resolve-local-colon sym)
      (let ((hit (hash-ref colon-path-memo sym +missing-colon+)))
        (if (not (eq? hit +missing-colon+))
          hit
          (let* ((s (symbol->string sym))
                 (res
                  (and (fx> (string-length s) 1) (char=? (string-ref s 0) #\:)
                       (let ((bare (substring s 1 (string-length s))))
                         (cond
                          ((and language (string=? bare (symbol->string language)))
                           (let ((p (path-normalize (path-expand "prelude.ss" root))))
                             (and (file-exists? p) p)))
                          ((string-prefix? identity-prefix bare)
                           (let* ((rel (substring bare (string-length identity-prefix) (string-length bare)))
                                  (p (path-normalize (path-expand (string-append rel ".ss") root))))
                             (and (file-exists? p) p)))
                          (else #f))))))
            (hash-put! colon-path-memo sym res)
            res))))
    ;; Map any scanned `unit`'s deps to canonical local `.ss` paths (memoized per unit path!).
    (def (unit-local-dep-paths unit)
      (let* ((upath (module-source-unit-path unit))
             (hit (hash-get dep-paths-memo upath)))
        (or hit
            (let ((res
                   (filter-map
                     (lambda (dep)
                       (let ((t (vector-ref dep 0)))
                         (cond
                          ((string? t) (and (file-exists? t) (path-normalize t)))
                          ((symbol? t) (resolve-local-colon t))
                          (else #f))))
                     (module-source-unit-deps unit))))
              (hash-put! dep-paths-memo upath res)
              res))))
    ;; Scan a batch of local `.ss` paths via SMP wavefront + persistent `.idx`.
    (def (scan-batch! paths)
      (let ((todo (delete-duplicates/hash (filter (lambda (p) (not (hash-key? scan-memo p))) paths))))
        (when (pair? todo)
          (let-values (((results dirty?)
                        (epoch-scan-units-batch! todo unit-index: unit-index
                                                 prelude-cache: prelude-cache
                                                 dir-pkg-cache: dir-pkg-cache
                                                 now: now)))
            (when dirty? (set-box! index-dirty-box #t))
            (for-each
              (lambda (entry)
                (let ((p (car entry))
                      (u (cadr entry))
                      (st (cddr entry)))
                  (hash-put! scan-memo p u)
                  (when st (epoch-watch-file! epoch p st))))
              results)))))
    ;; Inspect a module key via POO MOP `(unit-inspect module-unit 'build-spec epoch)`.
    (def inspected-modules (make-hash-table-eq))
    (def (inspect-module! key)
      (or (hash-get inspected-modules key)
          (let* ((mdir (hash-get dir-by-key key))
                 (iface (and mdir (path-normalize (path-expand "interface.ss" mdir)))))
            (unless (and mdir iface (file-exists? iface)) (bail #f))
            (let ((mu (unit-inspect (make-module-unit key mdir iface) 'build-spec epoch)))
              (unless mu (bail #f))
              (hash-put! inspected-modules key mu)
              mu))))
    ;; Lazily index any `mode: auto` window whose root contains `p` (`auto-cache` memoized).
    (def (ensure-auto-window-for-path! p)
      (when windows
        (for-each
          (lambda (w)
            (when (and (eq? (.ref w 'mode) 'auto) (not (hash-key? auto-cache w)))
              (let ((wroot (window-root-path w)))
                (when (and (string? wroot)
                           (or (equal? p wroot)
                               (string-prefix? (string-append wroot "/") p)))
                  (auto-owners-for w)))))
          windows)))
    ;; Find the owning module key for any `.ss` file inside a declared or auto
    ;; module directory (handles both `M/interface.ss` and `M/helper.ss` imports!).
    (def (owner-key-for-path p)
      (ensure-auto-window-for-path! p)
      (let walk ((dir (path-strip-trailing-directory-separator (path-directory p))))
        (cond
         ((or (string=? dir "") (string=? dir "/") (not (string-prefix? root dir))) #f)
         ((hash-get key-by-dir dir) => identity)
         (else
          (let ((parent (path-strip-trailing-directory-separator (path-directory dir))))
            (if (equal? parent dir) #f (walk parent)))))))
    ;; Compute owner closure in exact post-order (`module-closure`), including
    ;; transitive imports of a module's role files (and their local helpers!).
    (def (imported-owners-of key)
      (let* ((mu (inspect-module! key))
             (roles (.ref mu 'role-sources))
             (owners '())
             (seen-o (make-hash-table-eq))
             (seen-p (make-hash-table)))
        ;; Walk role files + any local helpers within the same owner (or imported
        ;; from other owners) to discover all referenced owner modules.
        (let lp ((frontier roles))
          (let ((todo (filter (lambda (p) (not (hash-key? seen-p p))) frontier)))
            (when (pair? todo)
              (for-each (lambda (p) (hash-put! seen-p p #t)) todo)
              (scan-batch! todo)
              (let ((next '()))
                (for-each
                  (lambda (rp)
                    (let ((u (hash-get scan-memo rp)))
                      (when u
                        (for-each
                          (lambda (dep-path)
                            (let ((okey (owner-key-for-path dep-path)))
                              (cond
                               ((and okey (not (eq? okey key)))
                                (unless (hash-key? seen-o okey)
                                  (when (hash-key? denied-by-key okey) (bail #f))
                                  (let ((w (hash-get window-by-key okey)))
                                    (when (and w (eq? (.ref w 'mode) 'explicit)
                                               (not (hash-key? selected-by-key okey)))
                                      (bail #f)))
                                  (hash-put! seen-o okey #t)
                                  (set! owners (cons okey owners))))
                               ((not (hash-key? seen-p dep-path))
                                (set! next (cons dep-path next))))))
                          (unit-local-dep-paths u)))))
                  todo)
                (when (pair? next) (lp (reverse next)))))))
        (reverse owners)))
    (def ordered-owners (module-closure root-keys identity imported-owners-of))
    ;; Inspect selected features for root modules via POO MOP `(unit-inspect feature-unit 'build-spec epoch)`.
    (def inspected-features-box (box '()))
    (def seen-features (make-hash-table-eq))
    (def (inspect-feature! owner-key feat-name)
      (let ((fid (string->symbol (string-append (symbol->string owner-key) "/" (symbol->string feat-name)))))
        (unless (hash-key? seen-features fid)
          (let* ((mu (inspect-module! owner-key))
                 (fdir (.ref mu 'feature-dir))
                 (fiface (and fdir (path-normalize (path-expand (string-append (symbol->string feat-name) "/interface.ss") fdir)))))
            (unless (and fdir fiface (file-exists? fiface)) (bail #f))
            (let ((fu (unit-inspect (make-feature-unit owner-key feat-name fiface) 'build-spec epoch)))
              (unless fu (bail #f))
              (for-each
                (lambda (imp) (unless (memq imp ordered-owners) (bail #f)))
                (.ref fu 'implied-modules))
              (hash-put! seen-features fid fu)
              (for-each
                (lambda (req)
                  (let* ((rs (symbol->string req))
                         (sep (string-rindex rs #\/)))
                    (unless sep (bail #f))
                    (let* ((req-owner-str (substring rs 0 sep))
                           (req-feat (string->symbol (substring rs (+ sep 1) (string-length rs))))
                           (req-owner
                            (if (string=? req-owner-str (symbol->string (.ref mu 'identity)))
                              owner-key
                              (let ((w (hash-get window-by-key owner-key)))
                                (window-key w (string->symbol req-owner-str))))))
                      (unless (memq req-owner ordered-owners) (bail #f))
                      (inspect-feature! req-owner req-feat))))
                (.ref fu 'requires))
              (set-box! inspected-features-box (cons fu (unbox inspected-features-box))))))))
    (def make-targets (make-hash-table))
    (def executable-bins (make-hash-table))
    (def library-demand-box (box '()))
    (def root-role-box (box '()))
    (def root-set (make-hash-table-eq))
    (def wave-seen (make-hash-table))
    (def emitted-paths (make-hash-table))
    (def emitted-ids (make-hash-table-eq))
    (def module-spec-box (box '()))
    (def retained-spec-box (box '()))
    (def identities-box (box '()))
    (def dfs-seen (make-hash-table))
    (def (emit-path! p target-row retained?)
      (unless (hash-key? emitted-paths p)
        (let ((u (hash-get scan-memo p)))
          (unless u (bail #f))
          (let* ((id (module-source-unit-identity u))
                 (id-str (symbol->string id)))
            (unless (or (and language (eq? id language))
                        (string-prefix? identity-prefix id-str))
              (bail #f))
            (when (hash-key? emitted-ids id)
              (unless (equal? (hash-ref emitted-ids id) p)
                (error "duplicate compiler identity in selected build Graph" id p (hash-ref emitted-ids id))))
            (let* ((rel-name (build-target-name id pkg-prefix language))
                   (expected (path-normalize (path-expand (string-append rel-name ".ss") root))))
              (unless (equal? expected p)
                (error "source target does not match repository path" rel-name p))
              (hash-put! emitted-paths p #t)
              (hash-put! emitted-ids id p)
              (set-box! identities-box (cons id (unbox identities-box)))
              (let ((row (cond
                          ((not target-row) `(gxc: ,rel-name))
                          ((string? target-row) rel-name)
                          (else `(,(car target-row) ,rel-name ,@(cddr target-row))))))
                (if retained?
                  (set-box! retained-spec-box (cons row (unbox retained-spec-box)))
                  (set-box! module-spec-box (cons row (unbox module-spec-box))))))))))
    (def (dfs-visit! p retained?)
      (unless (hash-key? dfs-seen p)
        (hash-put! dfs-seen p #t)
        (let ((u (hash-get scan-memo p)))
          (when u
            (for-each
              (lambda (dep-p) (dfs-visit! dep-p retained?))
              (unit-local-dep-paths u))
            (emit-path! p (or (hash-get make-targets p)
                              (and (not retained?) `(gxc: ,(symbol->string (module-source-unit-identity u)))))
                        retained?)))))
    ;; ── Pure imperative pipeline AFTER all local defs (avoids letrec* reordering!) ──
    (for-each (lambda (k) (hash-put! root-set k #t)) root-keys)
    (module-source-measure-operation 'v2-inspect-units
      (lambda ()
        (for-each
          (lambda (owner-key)
            (let ((row (hash-get decision-by-key owner-key)))
              (when row
                (let* ((sel (.ref row 'selection))
                       (flags (cond
                               ((.slot? sel 'selection-flags) (.ref sel 'selection-flags))
                               ((.slot? sel 'flags) (.ref sel 'flags))
                               (else '()))))
                  (for-each
                    (lambda (flag)
                      (let ((fs (symbol->string flag)))
                        (when (and (fx> (string-length fs) 1) (char=? (string-ref fs 0) #\+))
                          (inspect-feature! owner-key (string->symbol (substring fs 1 (string-length fs)))))))
                    flags)))))
          ordered-owners)
        (for-each
          (lambda (owner-key)
            (let* ((mu (inspect-module! owner-key))
                   (proj (unit-project mu 'std-make-spec epoch))
                   (mroot (.ref proj 'module-root))
                   (roles (.ref proj 'role-sources))
                   (all-btargets (.ref proj 'build-targets))
                   (btargets (if (hash-key? root-set owner-key)
                               all-btargets
                               (filter pair? all-btargets))))
              (for-each (lambda (rp) (set-box! root-role-box (cons rp (unbox root-role-box)))) roles)
              (for-each
                (lambda (spec-row)
                  (unless (make-target? spec-row) (error "invalid Module Make target" spec-row))
                  (let* ((name (if (string? spec-row) spec-row (cadr spec-row)))
                         (kind (if (string? spec-row) gxc: (car spec-row)))
                         (opts (if (string? spec-row) '() (cddr spec-row)))
                         (p (confined-source-path mroot name))
                         (resolved (resolve-make-target-inputs spec-row root
                                     (lambda (inp)
                                       (when (and (pair? inp) (string? (car inp)))
                                         (epoch-watch-file! epoch (car inp)))))))
                    (when (hash-key? make-targets p)
                      (if (equal? (hash-ref make-targets p) resolved)
                        (error "duplicate Module Make target" owner-key resolved)
                        (error "conflicting Module Make targets" (hash-ref make-targets p) resolved)))
                    (when (eq? kind exe:)
                      (let ((bin (pgetq bin: opts (path-strip-directory name))))
                        (when (hash-key? executable-bins bin)
                          (error "programs share one binary output" bin (hash-ref executable-bins bin) p))
                        (hash-put! executable-bins bin p)))
                    (hash-put! make-targets p resolved)
                    (set-box! library-demand-box (cons p (unbox library-demand-box)))))
                btargets)))
          ordered-owners)
        (for-each
          (lambda (fu)
            (let ((proj (unit-project fu 'std-make-spec epoch)))
              (set-box! library-demand-box (cons (.ref proj 'interface-path) (unbox library-demand-box)))))
          (reverse (unbox inspected-features-box)))))
    (let* ((root-role-paths (reverse (unbox root-role-box)))
           (library-demand-paths (reverse (unbox library-demand-box)))
           (retained-paths
            (map (lambda (t)
                   (let ((name (if (string? t) t (cadr t))))
                     (confined-source-path root name)))
                 retained))
           (initial-wave
            (delete-duplicates/hash (append root-role-paths library-demand-paths retained-paths))))
      ;; ── SMP Parallel Wavefront Pre-Scan over the entire transitive closure! ──
      (module-source-measure-operation 'v2-wavefront-scan
        (lambda ()
          (let wavefront ((frontier initial-wave))
            (let ((unseen (filter (lambda (p) (not (hash-key? wave-seen p))) frontier)))
              (when (pair? unseen)
                (for-each (lambda (p) (hash-put! wave-seen p #t)) unseen)
                (scan-batch! unseen)
                (let ((next '()))
                  (for-each
                    (lambda (p)
                      (let ((u (hash-get scan-memo p)))
                        (when u
                          (when (or (module-source-unit-local-import-macro? u)
                                    (module-source-unit-dynamic-import? u))
                            (bail #f))
                          (for-each
                            (lambda (dep)
                              (let ((t (vector-ref dep 0)))
                                (cond
                                 ((string? t)
                                  (when (file-exists? t)
                                    (let ((np (path-normalize t)))
                                      (unless (hash-key? wave-seen np)
                                        (set! next (cons np next))))))
                                 ((symbol? t)
                                  (let ((lp (resolve-local-colon t)))
                                    (if lp
                                      (unless (hash-key? wave-seen lp)
                                        (set! next (cons lp next)))
                                      (when (foreign-import-macro-risk? ssi-cache ssi-disk-cache ssi-dirty-box now dep
                                              (module-source-unit-unknown-heads u))
                                        (bail #f))))))))
                            (module-source-unit-deps u)))))
                    unseen)
                  (when (pair? next) (wavefront (reverse next)))))))))
      ;; Bail if `init.ss` itself entered the target closure (compiled-init lowering).
      (when (hash-key? wave-seen init-norm) (bail #f))
      ;; Harvest explicit `(gxc: mod (extra-inputs: ...) ...)` target options from
      ;; transitive module owners discovered during the wavefront import scan
      ;; (including `mode: auto` windows), strictly scoped to files in `wave-seen`.
      (module-source-measure-operation 'v2-transitive-owner-targets
        (lambda ()
          (let ((extra-owners '())
                (seen-eo (make-hash-table-eq)))
            (hash-for-each
              (lambda (wp _present)
                (let ((okey (owner-key-for-path wp)))
                  (when (and okey
                             (not (hash-key? inspected-modules okey))
                             (not (hash-key? seen-eo okey))
                             (not (hash-key? denied-by-key okey)))
                    (hash-put! seen-eo okey #t)
                    (set! extra-owners (cons okey extra-owners)))))
              wave-seen)
            (for-each
              (lambda (okey)
                (let* ((mu (inspect-module! okey))
                       (proj (unit-project mu 'std-make-spec epoch))
                       (mroot (.ref proj 'module-root)))
                  (for-each
                    (lambda (spec-row)
                      (when (and (pair? spec-row) (eq? (car spec-row) gxc:))
                        (unless (make-target? spec-row) (error "invalid Module Make target" spec-row))
                        (let ((p (confined-source-path mroot (cadr spec-row))))
                          (when (hash-key? wave-seen p)
                            (let ((resolved (resolve-make-target-inputs spec-row root
                                              (lambda (inp)
                                                (when (and (pair? inp) (string? (car inp)))
                                                  (epoch-watch-file! epoch (car inp)))))))
                              (when (hash-key? make-targets p)
                                (if (equal? (hash-ref make-targets p) resolved)
                                  (error "duplicate Module Make target" okey resolved)
                                  (error "conflicting Module Make targets" (hash-ref make-targets p) resolved)))
                              (hash-put! make-targets p resolved))))))
                    (.ref proj 'build-targets))))
              (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b))) extra-owners)))))
      ;; ── Deterministic Post-Order DFS matching `source/build.ss` + `build-projection.ss` ──
      (module-source-measure-operation 'v2-dfs-emit
        (lambda ()
          ;; 1. Direct module role files first (exact owner order), then any
          ;; local `.ss` dependencies imported by those roles (e.g. modules
          ;; without a separate build.ss whose objects.ss imports libraries).
          (for-each
            (lambda (rp)
              (emit-path! rp (hash-get make-targets rp) #f))
            root-role-paths)
          (for-each
            (lambda (rp)
              (let ((u (hash-get scan-memo rp)))
                (when u
                  (for-each (lambda (dep-p) (dfs-visit! dep-p #f))
                            (unit-local-dep-paths u)))))
            root-role-paths)
          ;; 2. Explicit build.ss + selected feature demands in post-order DFS.
          (for-each (lambda (p) (dfs-visit! p #f)) library-demand-paths)
          ;; 3. Retained package build roots (if any).
          (for-each
            (lambda (t p)
              (dfs-visit! p #t)
              (unless (hash-key? emitted-paths p)
                (emit-path! p t #t)))
            retained retained-paths)))
      (let* ((final-module-spec (reverse (unbox module-spec-box)))
             (final-retained-spec (reverse (unbox retained-spec-box)))
             (final-spec (append final-module-spec final-retained-spec))
             (final-identities (reverse (unbox identities-box))))
        (module-source-measure-operation 'v2-validate-and-store
          (lambda ()
            (verify-build-spec-rows! final-spec)
            (when (unbox index-dirty-box)
              (epoch-store-unit-index! root unit-index))
            (when (unbox ssi-dirty-box)
              (epoch-store-ssi-macro-cache! ssi-disk-cache))
            (let ((stamps (epoch-stamps-vector epoch))
                  (store (.ref epoch 'store)))
              (epoch-store-build-spec! init-norm declaration command-datum retained
                                       stamps final-spec final-identities #f)
              ;; When :std/make/cas is active (e.g. build.ss --cas / daemon / remote CAS),
              ;; mirror the verified BuildSpec manifest into the shared CAS store + auto-GC.
              (when (eq? (.ref store 'backend) 'std-cas)
                (epoch-store-write! store 'specs
                  (list init-norm command-datum retained)
                  (vector stamps final-spec final-identities #f))
                (epoch-store-gc! store))
              (.o (spec := final-spec)
                  (identities := final-identities)
                  (foreign? := #f)
                  (stamps := stamps)))))))))
