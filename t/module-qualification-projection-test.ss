;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Init-owned qualification discovery uses the existing selected test source.
(import :std/test :clan/poo/object
        (only-in :std/error Error? Error-message)
        (only-in :std/io/tempfile make-temporary-file-name clear-temporary-file!)
        (only-in :tao3k/yuanxu/module-system/interface yuanxu-load-modules)
        (only-in :tao3k/yuanxu/module-system/source/init module-init-intent)
        (only-in :tao3k/yuanxu/module-system/source/directory module-directory-context)
        (only-in :tao3k/yuanxu/module-system/building/interface yuanxu-init-build)
        (only-in :tao3k/yuanxu/module-system/building/test-projection
                 module-test-projection admit-module-test-layout!)
        (only-in :clan/poo/type Type.)
        (only-in :tao3k/yuanxu/observability/testing-fixture yuanxu-test-fixture))
(export module-qualification-projection-test)

(def (write-source path text)
  (create-directory* (path-directory path))
  (call-with-output-file (list path: path truncate: #t) (cut display text <>)))
(.def Workspace
  .acquire: (lambda ()
              (let (root (make-temporary-file-name "qualification-projection-"))
                (create-directory root)
                (write-source (path-expand "gerbil.pkg" root)
                  "(package: qualification-projection prelude: :tao3k/yuanxu/module-system/source/module-prelude)\n")
                root))
  .release: (lambda (root)
              (clear-temporary-file! root)
              (check-equal? (file-exists? root) #f)))
(def ScopeContract
  (.cc Type. identity: 'qualification/scope .element?: object?))
(def (read-publication source)
  (def metadata (.get source metadata))
  (def owner (cdr (or (assq 'declaration-id metadata) (assq 'module-id metadata))))
  (unless (memq owner '(json-schema funflow team/json-schema))
    (error "unselected publication must stay cold"))
  (.o identity: owner features: (.o)
      core: (.o scope-contract: ScopeContract
                exports: (error "test discovery must not construct scope"))))

(def module-qualification-projection-test
  (test-suite "Init-owned qualification source projection"
    (yuanxu-test-fixture "complete layout refuses misplaced suites, unknown owners and omissions"
      (root Workspace)
      (def init (path-expand "init.ss" root))
      (write-source init
        "(yuanxu! :load-modules \"./modules\" mode: explicit mount: Test :test-dir \"./t\" (json-schema))\n")
      (write-source (path-expand "modules/json-schema/interface.ss" root)
        "(.def Published identity: 'json-schema)\n")
      (def suite (path-expand "t/yanxu/Test/json-schema/value-test.ss" root))
      (write-source suite "(error \"layout checks must not import a test\")\n")
      (def (admit published)
        (def context (module-directory-context init
                       (lambda (_) (error "layout checks must not load a publication"))
                       publication-prepares-source?: #t))
        (admit-module-test-layout! context published require-owner-tests?: #t))
      (def (refusal-as expected)
        (lambda (failure) (and (Error? failure) (equal? (Error-message failure) expected))))
      (check-equal? (admit (list suite)) (list suite))
      (check-exception (admit '()) (refusal-as "Loader test publication does not match the test tree"))
      (def misplaced (path-expand "t/modules/json-schema/value-test.ss" root))
      (write-source misplaced "")
      (check-exception (admit (list suite)) (refusal-as "module test is outside the Loader test tree"))
      (delete-file misplaced)
      (write-source (path-expand "t/yanxu/Test/undeclared/value-test.ss" root) "")
      (check-exception (admit (list suite)) (refusal-as "no Loader owner for test directory")))
    (yuanxu-test-fixture "an empty Loader still owns its declared test directory"
      (root Workspace)
      (def init (path-expand "init.ss" root))
      (write-source init
        "(yuanxu! :load-modules \"./modules\" mode: auto :test-dir \"./t\")\n")
      (create-directory (path-expand "modules" root))
      (write-source (path-expand "t/unassigned-test.ss" root) "")
      (def context (module-directory-context init
                     (lambda (_) (error "empty Loader must not read a publication"))
                     publication-prepares-source?: #t))
      (check-exception (admit-module-test-layout! context '())
        (lambda (failure)
          (and (Error? failure)
               (equal? (Error-message failure) "module test is outside the Loader test tree")))))
    (yuanxu-test-fixture "multi-owner guards isolate changes and preserve requested order"
      (root Workspace)
      (for-each
        (lambda (owner)
          (let (directory (path-expand (string-append "modules/" (symbol->string owner)) root))
            (for-each
              (lambda (name) (write-source (path-expand name directory) "(def Config #t)\n"))
              '("types.ss" "objects.ss" "config.ss"))
            (write-source (path-expand "interface.ss" directory)
              (string-append "(.def Published identity: '" (symbol->string owner) ")\n"))))
        '(json-schema funflow))
      (def init (path-expand "yuanxu-init.ss" root))
      (write-source init
        "(yuanxu! :load-modules \"./modules\" mode: explicit mount: Libraries :test-dir \"./checks/t\" (json-schema) (funflow) (poison disable: #t))\n")
      (def json (path-expand "checks/t/yanxu/Libraries/json-schema/value-test.ss" root))
      (def flow (path-expand "checks/t/yanxu/Libraries/funflow/job-test.ss" root))
      (def helper (path-expand "checks/t/yanxu/Libraries/json-schema/fixtures.ss" root))
      (def outside (path-expand "checks/t/yanxu/Other/json-schema/wrong-test.ss" root))
      (def flat (path-expand "checks/t/Libraries/json-schema/legacy-test.ss" root))
      (for-each (lambda (file) (write-source file "(error \"discovery stays inert\")\n"))
        (list json flow helper outside flat))
      (def view (yuanxu-load-modules init read-publication: read-publication))
      (def json-tests (module-test-projection view '(json-schema) 'qualification))
      (def flow-tests (module-test-projection view '(funflow) 'qualification))
      (def both (module-test-projection view '(json-schema funflow) 'qualification))
      (check-equal? (.get both spec) (list json flow))
      (check-equal? (.get both spec) (append (.get json-tests spec) (.get flow-tests spec)))
      (check-equal? (eq? (.get json-tests selected-graph) (.get both selected-graph)) #t)
      (check-equal? (eq? (.get flow-tests selected-graph) (.get both selected-graph)) #t)
      (check-equal? (.get (module-test-projection view '(funflow json-schema) 'qualification) spec)
        (list flow json))
      (check-exception (module-test-projection view '(funflow funflow) 'qualification) error?)
      (check-exception (module-test-projection view '(json-schema poison) 'qualification) error?)
      (write-source helper "(error \"changed JsonSchema helper\")\n")
      (check-exception ((.get json-tests admit-current)) error?)
      (check-exception ((.get both admit-current)) error?)
      ((.get flow-tests admit-current))
      (def fresh (module-test-projection view '(json-schema funflow) 'qualification))
      (write-source flow "(error \"changed Funflow test\")\n")
      (check-exception ((.get flow-tests admit-current)) error?)
      (check-exception ((.get fresh admit-current)) error?)
      ;; Removing rename invalidates the old epoch. Auto discovery then uses
      ;; the loader directory name.
      (write-source init
        "(yuanxu! :load-modules \"./modules\" mode: auto :test-dir \"./t\")\n")
      (check-exception ((.get fresh admit-current)) error?)
      (def auto-file (path-expand "t/yanxu/modules/json-schema/auto-test.ss" root))
      (write-source auto-file "(error \"discovery stays inert\")\n")
      (write-source (path-expand "modules/facade/interface.ss" root)
        "(import \"ordinary.ss\") (export (import: \"ordinary.ss\"))\n")
      (def auto-view (yuanxu-load-modules init read-publication: read-publication))
      (check-equal?
        (.get (module-test-projection auto-view #f 'qualification) spec)
        (list auto-file))
      (check-equal? (.get auto-view selected-graph module-order)
        '(qualification-projection/modules/funflow/interface
          qualification-projection/modules/json-schema/interface)))
    (yuanxu-test-fixture "bounded discovery, helper guards, rename and selection rejection"
      (root Workspace)
      ;; A single-root loader uses its directory name when rename is absent.
      (def module-root (path-expand "libraries/json-schema" root))
      (for-each
        (lambda (name) (write-source (path-expand name module-root) "(def Config #t)\n"))
        '("types.ss" "objects.ss" "config.ss"))
      (write-source (path-expand "interface.ss" module-root)
        "(.def Published identity: 'json-schema)\n")
      (write-source (path-expand "tests/atomic-test.ss" module-root)
        "(error \"discovery must not evaluate atomic test\")\n")
      (def init (path-expand "init.ss" root))
      (write-source init
        "(yuanxu! :test-dir \"./t\" mode: explicit source: \"./libraries\" (json-schema) (poison disable: #t))\n")
      (def owner (path-expand "t/yanxu/libraries/json-schema" root))
      (def file (path-expand "first-test.ss" owner))
      (def helper (path-expand "fixtures.ss" owner))
      (write-source file "(error \"discovery must not execute qualification\")\n")
      (write-source helper "(error \"helper must not be imported\")\n")
      ;; A non-directory unselected owner would fail if discovery traversed it.
      (write-source (path-expand "t/yanxu/libraries/poison" root) "poison")
      (def view (yuanxu-load-modules init read-publication: read-publication))
      (def atomic (module-test-projection view))
      (def selected (module-test-projection view '(json-schema) 'qualification))
      (check-equal? (.get selected spec) (list file))
      (check-equal? (.ref/cached selected 'selected-graph) #f)
      (check-equal? (.ref/cached view 'selected-graph) #f)
      (check-exception (module-test-projection view '(poison) 'qualification) error?)
      (write-source (path-expand "t/yanxu/libraries/poison" root) "changed unselected")
      ((.get selected admit-current))
      (write-source helper "(error \"changed helper\")\n")
      ((.get atomic admit-current))
      (check-exception ((.get selected admit-current)) error?)
      (def renamed (module-test-projection view '(json-schema) 'qualification))
      (def next (path-expand "renamed-test.ss" owner))
      (rename-file file next)
      (check-exception ((.get renamed admit-current)) error?)
      (def fresh (module-test-projection view '(json-schema) 'qualification))
      (check-equal? (.get fresh spec) (list next))
      (write-source (path-expand "second-test.ss" owner) "(error \"added\")\n")
      (check-exception ((.get fresh admit-current)) error?)
      (def edited (module-test-projection view '(json-schema) 'qualification))
      (write-source next "(error \"edited selected test\")\n")
      (check-exception ((.get edited admit-current)) error?))

    (yuanxu-test-fixture "absent qualification discovery is guarded without loading a suite"
      (root Workspace)
      (def module-root (path-expand "modules/json-schema" root))
      (for-each
        (lambda (name) (write-source (path-expand name module-root) "(def Config #t)\n"))
        '("types.ss" "objects.ss" "config.ss"))
      (write-source (path-expand "interface.ss" module-root)
        "(.def Published identity: 'json-schema)\n")
      (def init (path-expand "init.ss" root))
      (write-source init "(yuanxu! :test-dir \"./t\" mode: explicit source: \"./modules\" (json-schema))\n")
      (def view (yuanxu-load-modules init read-publication: read-publication))
      (def selected (module-test-projection view #f 'qualification))
      (check-equal? (.get selected spec) '())
      (write-source (path-expand "t/yanxu/modules/json-schema/new-test.ss" root)
        "(error \"new qualification\")\n")
      (check-exception ((.get selected admit-current)) error?))

    (yuanxu-test-fixture "qualified owner identity and namespace ancestor guards"
      (root Workspace)
      (def module-root (path-expand "modules/json-schema" root))
      (for-each
        (lambda (name) (write-source (path-expand name module-root) "(def Config #t)\n"))
        '("types.ss" "objects.ss" "config.ss"))
      (write-source (path-expand "interface.ss" module-root)
        "(.def Published identity: 'team/json-schema)\n")
      (def init (path-expand "init.ss" root))
      (write-source init
        "(yuanxu! :test-dir \"./t\" mode: explicit source: \"./modules\" :team (json-schema @ \"./modules/json-schema\"))\n")
      (def namespace (path-expand "t/yanxu/modules/team" root))
      (def file (path-expand "json-schema/nested-test.ss" namespace))
      (write-source file "(error \"selected namespace body remains cold\")\n")
      (def view (yuanxu-load-modules init read-publication: read-publication))
      (def selected (module-test-projection view '(team/json-schema) 'qualification))
      (check-equal? (.get selected spec) (list file))
      (rename-file namespace (path-expand "t/yanxu/modules/moved" root))
      (create-symbolic-link (path-expand "t/yanxu/modules/moved" root) namespace)
      (check-exception ((.get selected admit-current)) error?)
      (check-exception (module-test-projection view '(team/json-schema) 'qualification) error?))

    (yuanxu-test-fixture "qualification ancestor symlinks are rejected"
      (root Workspace)
      (def module-root (path-expand "modules/json-schema" root))
      (for-each
        (lambda (name) (write-source (path-expand name module-root) "(def Config #t)\n"))
        '("types.ss" "objects.ss" "config.ss"))
      (write-source (path-expand "interface.ss" module-root)
        "(.def Published identity: 'json-schema)\n")
      (def init (path-expand "init.ss" root))
      (write-source init "(yuanxu! :test-dir \"./t\" mode: explicit source: \"./modules\" (json-schema))\n")
      (create-directory (path-expand "outside" root))
      (create-symbolic-link (path-expand "outside" root) (path-expand "t" root))
      (def view (yuanxu-load-modules init read-publication: read-publication))
      (check-exception (module-test-projection view #f 'qualification) error?))

    (yuanxu-test-fixture "aggregate qualification automatically enforces yuanxu! test-layout policy"
      (root Workspace)
      (def (refusal-as expected)
        (lambda (failure) (and (Error? failure) (equal? (Error-message failure) expected))))
      (for-each
        (lambda (name)
          (write-source (path-expand (string-append "modules/json-schema/" name) root) "(def Config #t)\n"))
        '("types.ss" "objects.ss" "config.ss"))
      (write-source (path-expand "modules/json-schema/interface.ss" root)
        "(.def Published identity: 'json-schema)\n")
      (def init (path-expand "init.ss" root))
      (write-source init
        (string-append
          "(yuanxu!\n"
          "  :test-independent-dirs (\"fixtures\" \"library\")\n"
          "  require-owner-tests?: #t\n"
          "  :load-modules \"./modules\" mode: explicit mount: Test :test-dir \"./t\"\n"
          "  (json-schema))\n"))
      ;; Missing mandatory owner suite is automatically rejected without manual layout call.
      (def empty-view (yuanxu-load-modules init read-publication: read-publication))
      (check-exception (module-test-projection empty-view #f 'qualification)
        (refusal-as "Loader owner has no published tests"))
      ;; Independent suites declared in yuanxu! are admitted alongside owner suites.
      (def owner-suite (path-expand "t/yanxu/Test/json-schema/value-test.ss" root))
      (write-source owner-suite "(error \"discovery must stay inert\")\n")
      (write-source (path-expand "t/fixtures/fixture-smoke-test.ss" root) "(error \"inert\")\n")
      (write-source (path-expand "t/library/helper-test.ss" root) "(error \"inert\")\n")
      (def valid-view (yuanxu-load-modules init read-publication: read-publication))
      (def qualification (module-test-projection valid-view #f 'qualification))
      (check-equal? (.get qualification spec) (list owner-suite))
      ((.get qualification admit-current))
      ;; Dropping a stray flat test after discovery invalidates admit-current automatically.
      (def flat-stray (path-expand "t/flat-stray-test.ss" root))
      (write-source flat-stray "(error \"inert\")\n")
      (check-exception ((.get qualification admit-current))
        (refusal-as "module test is outside the Loader test tree"))
      (check-exception (module-test-projection valid-view #f 'qualification)
        (refusal-as "module test is outside the Loader test tree"))
      (delete-file flat-stray)
      ;; Undeclared subdirectory tests are rejected too.
      (def dir-stray (path-expand "t/undeclared/stray-test.ss" root))
      (write-source dir-stray "(error \"inert\")\n")
      (check-exception (module-test-projection valid-view #f 'qualification)
        (refusal-as "module test is outside the Loader test tree"))
      (delete-file dir-stray)
      ;; Unknown owner under t/yanxu is rejected automatically.
      (def unknown-owner (path-expand "t/yanxu/Test/ghost/ghost-test.ss" root))
      (write-source unknown-owner "(error \"inert\")\n")
      (check-exception (module-test-projection valid-view #f 'qualification)
        (refusal-as "no Loader owner for test directory"))
      (delete-file unknown-owner)
      (delete-directory (path-directory unknown-owner))
      ((.get qualification admit-current)))

    (yuanxu-test-fixture "full package std-make-spec automatically enforces yuanxu! test-layout policy"
      (root Workspace)
      (def (refusal-as expected)
        (lambda (failure) (and (Error? failure) (equal? (Error-message failure) expected))))
      (def module-root (path-expand "modules/json-schema" root))
      (write-source (path-expand "types.ss" module-root)
        "(import (only-in :clan/poo/type Type.) (only-in :clan/poo/object object?)) (def ScopeContract (.cc Type. identity: 'fixture .element?: object?)) (export ScopeContract)\n")
      (write-source (path-expand "objects.ss" module-root)
        "(import (only-in :clan/poo/object .o)) (def Scope (.o)) (export Scope)\n")
      (write-source (path-expand "interface.ss" module-root)
        "(import :clan/poo/object \"./types.ss\" \"./objects.ss\") (export Published) (.def Published identity: 'json-schema core: (.o scope-contract: ScopeContract exports: Scope) features: (.o))\n")
      (def declaration
        '(yuanxu! :load-modules "./modules" mode: explicit mount: Test :test-dir "./t" (json-schema)))
      (def init (path-expand "init.ss" root))
      (write-source init
        (call-with-output-string
          (lambda (port)
            (display "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n" port)
            (write declaration port)
            (newline port))))
      ;; A stray flat test under ./t fails std-make-spec automatically at build time.
      (def stray (path-expand "t/flat-build-stray-test.ss" root))
      (write-source stray "(error \"build must never evaluate tests\")\n")
      (let-values (((bad-exports _getter) (yuanxu-init-build init declaration)))
        (check-exception (.get bad-exports std-make-spec)
          (refusal-as "module test is outside the Loader test tree")))
      ;; Moving the test under t/yanxu/Test/json-schema/ admits std-make-spec cleanly.
      (delete-file stray)
      (write-source (path-expand "t/yanxu/Test/json-schema/admitted-test.ss" root)
        "(error \"build must never evaluate tests\")\n")
      (let-values (((good-exports _getter) (yuanxu-init-build init declaration)))
        (check (.get good-exports std-make-spec) ? pair?)
        (check ((.get good-exports tests admit-layout)) ? pair?))
      ;; A library-only yuanxu! without :test-dir does not fail std-make-spec on
      ;; an undeclared ./t, while demanding tests qualification still fails closed.
      (def lib-only-decl '(yuanxu! :load-modules "./modules" mode: explicit mount: Test (json-schema)))
      (write-source init
        (call-with-output-string
          (lambda (port)
            (display "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n" port)
            (write lib-only-decl port)
            (newline port))))
      (write-source stray "(error \"build must never evaluate tests\")\n")
      (let-values (((lib-exports _getter) (yuanxu-init-build init lib-only-decl)))
        (check (.get lib-exports std-make-spec) ? pair?)
        (check-exception (.get lib-exports tests qualification spec)
          (refusal-as "module test is outside the Loader test tree"))))

    (test-case "malformed yuanxu! test-layout options fail closed"
      (for-each
        (lambda (form)
          (check-exception (module-init-intent (list form) "init.ss") error?))
        '((yuanxu! :test-independent-dirs ("yanxu") mode: explicit source: "./modules" (a))
          (yuanxu! :test-independent-dirs ("../escape") mode: explicit source: "./modules" (a))
          (yuanxu! :test-independent-dirs ("a/b") mode: explicit source: "./modules" (a))
          (yuanxu! :test-independent-dirs ("fixtures" "fixtures") mode: explicit source: "./modules" (a))
          (yuanxu! :test-independent-dirs "fixtures" mode: explicit source: "./modules" (a))
          (yuanxu! require-owner-tests?: yes mode: explicit source: "./modules" (a))
          (yuanxu! allow-root-independent-tests?: 1 mode: explicit source: "./modules" (a))
          (yuanxu! require-owner-tests?: #t require-owner-tests?: #f
                   :load-modules "./modules" mode: explicit (a)))))))
