;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import (only-in :std/test test-suite check-equal? check-exception)
        (only-in :std/source this-source-file)
        (only-in :std/io/tempfile make-temporary-file-name)
        (only-in :clan/poo/object .o .get .ref .slot?)
        (only-in :gerbil/expander core-import-module core-module->prelude-context
                 make-top-context current-expander-context eval-syntax)
        (only-in :tao3k/yuanxu/core-spec core-spec)
        (only-in :tao3k/yuanxu/observability/testing-case yuanxu-test-case)
        (only-in :tao3k/yuanxu/module-system/interface yuanxu-load-modules)
        (only-in :tao3k/yuanxu/module-system/source/admission module-source-type)
        (only-in :tao3k/yuanxu/module-system/source/directory module-directory-context)
        :tao3k/yuanxu/module-system/source/role-preludes)
(export module-role-prelude-test)

(def (write-file path text)
  (create-directory* (path-directory path))
  (call-with-output-file (list path: path truncate: #t)
    (lambda (port) (display text port))))

(def (remove-tree path)
  (when (module-source-type path)
    (if (eq? (module-source-type path) 'directory)
      (begin
        (for-each (lambda (name) (remove-tree (path-expand name path))) (directory-files path))
        (delete-directory path))
      (delete-file path))))

(def (with-temp-package files action)
  (let (root (make-temporary-file-name "role-prelude-"))
    (dynamic-wind
     (lambda ()
       (create-directory* root)
       (write-file (path-expand "gerbil.pkg" root)
         (string-append "(package: " (symbol->string (gensym 'role-prelude-pkg-)) ")\n"))
       (for-each (lambda (entry) (write-file (path-expand (car entry) root) (cdr entry))) files))
     (lambda () (action root))
     (lambda () (remove-tree root)))))

(def (make-dummy-module name)
  (let ((dir (string-append "modules/" name)))
    (list
     (cons (string-append dir "/types.ss")
           "(import (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (Record tag: (list String)))\n")
     (cons (string-append dir "/objects.ss")
           "(export DummyObj.)\n(.def DummyObj. ok: #t)\n")
     (cons (string-append dir "/config.ss")
           (string-append "(export Config)\n(.def Config tag: \"" name "\")\n"))
     (cons (string-append dir "/interface.ss")
           (string-append "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n"
                          "(export Mod)\n(.def Mod identity: '" name
                          " core: (.o scope-contract: ScopeContract exports: Config) features: (.o))\n")))))

(def module-role-prelude-test
  (test-suite "Per-role prelude collection, isolation, and O(1) scaling"
    (yuanxu-test-case "core-spec stays free of selected modules and defaults stay lean"
      ;; Selected Module targets under modules/ come from init.exports, never core-spec.
      (check-equal? (filter (lambda (entry) (and (string? entry) (string-prefix? "modules/" entry)))
                            core-spec)
                    '())
      (check-equal? (yuanxu-role-prelude-for-role yuanxu-default-role-preludes 'interface)
                    ':tao3k/yuanxu/module-system/source/config-prelude)
      (for-each
        (lambda (role)
          (check-equal? (yuanxu-role-prelude-for-role yuanxu-default-role-preludes role)
                        ':tao3k/yuanxu/module-system/source/module-prelude))
        '(types objects func syntax config build))
      (check-equal? (yuanxu-role-prelude-for-file "/tmp/demo/helper.ss") #f))

    (yuanxu-test-case "interface role-prelude: collects per role, normalizes relative libs, and refuses conflicts"
      (def rows-a
        (yuanxu-interface-role-prelude-declarations
          '((import "./types.ss")
            (.def JsonSchema
              identity: 'json-schema
              role-prelude: (.o config: '((only-in "./json-proto.ss" json-proto)))))
          'tao3k/yuanxu/modules/json-schema/interface))
      (def collected
        (yuanxu-collect-role-preludes
          (list (list 'tao3k/yuanxu/modules/json-schema/interface
                      "/tmp/core/modules/json-schema"
                      rows-a))))
      (check-equal? (.ref (.ref collected 'extensions) 'config)
                    '((tao3k/yuanxu/modules/json-schema/interface
                       only-in :tao3k/yuanxu/modules/json-schema/json-proto json-proto)))
      ;; Non-config roles receive zero extensions.
      (check-equal? (.slot? (.ref collected 'extensions) 'types) #f)
      (check-equal? (.slot? (.ref collected 'extensions) 'objects) #f)
      ;; Self-cycle exclusion: a contributor's own config.ss uses the base prelude.
      (check-equal? (yuanxu-role-prelude-for-file "/tmp/core/modules/json-schema/config.ss" collected)
                    ':tao3k/yuanxu/module-system/source/module-prelude)
      ;; Conflicting overrides for the same role are refused.
      (check-exception
        (yuanxu-collect-role-preludes
          '((pkg/mod-a (config . :custom/pkg/prelude-a))
            (pkg/mod-b (config . :custom/pkg/prelude-b))))
        error?)
      ;; Conflicting exported symbol names for the same role are refused.
      (check-exception
        (yuanxu-collect-role-preludes
          '((pkg/mod-a (config . ((only-in :pkg/a json-proto))))
            (pkg/mod-b (config . ((only-in :pkg/b json-proto))))))
        error?))

    (yuanxu-test-case "real Core init collects json-schema role-prelude for config only"
      (def core-root (path-expand ".." (path-directory (this-source-file))))
      (def view (yuanxu-load-modules (path-expand "init.ss" core-root)))
      (def collected (yuanxu-selected-graph-role-preludes (.get view selected-graph)))
      (check-equal? (.ref (.ref collected 'extensions) 'config)
                    '((tao3k/yuanxu/modules/json-schema/interface
                       only-in :tao3k/yuanxu/modules/json-schema/json-proto json-proto)))
      (check-equal? (.slot? (.ref collected 'extensions) 'types) #f)
      (check-equal? (.slot? (.ref collected 'extensions) 'objects) #f)
      (check-equal? (.slot? (.ref collected 'extensions) 'func) #f))

    (yuanxu-test-case "selecting a role-prelude contributor via yuanxu! injects macro into config.ss with weak shadowing and re-admission"
      (with-temp-package
        '(("init.ss" .
           "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n(yuanxu!\n  :load-modules \"./modules\" mode: explicit mount: Modules (dsl) (demo) (shadowed))\n")
          ;; Local contributor module: exposes a source-relative JSON layer macro for config role.
          ("modules/dsl/types.ss" .
           "(import (only-in :clan/poo/object .cc) (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (.cc (Record kind: (list String)) identity: 'dsl/scope))\n")
          ("modules/dsl/objects.ss" .
           "(export DslObj.)\n(.def DslObj. ok: #t)\n")
          ("modules/dsl/dsl-proto.ss" .
           "(import :std/source (only-in :clan/poo/object .o) (only-in :tao3k/yuanxu/module-system/source/observations module-source-read))\n(export dsl-json-layer dsl-json-layer-at)\n(def (dsl-json-layer-at path dir)\n  (let ((text (module-source-read (path-expand path dir))))\n    (.o raw: text)))\n(defsyntax (dsl-json-layer stx)\n  (syntax-case stx ()\n    ((_ path)\n     (with-syntax ((dir (stx-source-directory stx)))\n       #'(dsl-json-layer-at path 'dir)))))\n")
          ("modules/dsl/config.ss" .
           "(export Config)\n(.def Config kind: \"dsl\")\n")
          ("modules/dsl/interface.ss" .
           "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n(export Dsl)\n(.def Dsl\n  identity: 'dsl\n  tags: '(test)\n  role-prelude: (.o config: '((only-in \"./dsl-proto.ss\" dsl-json-layer)))\n  core: (.o scope-contract: ScopeContract exports: Config)\n  features: (.o))\n")
          ("modules/demo/types.ss" .
           "(import (only-in :clan/poo/object .cc) (only-in :clan/poo/type Record String))\n(export DemoScopeContract)\n(def DemoScopeContract (.cc (Record raw: (list String)) identity: 'demo/scope))\n")
          ("modules/demo/objects.ss" .
           "(export DemoObj.)\n(.def DemoObj. ok: #t)\n")
          ("modules/demo/layer.txt" . "v1")
          ;; Zero import for .def or dsl-json-layer: collected from selected (dsl).
          ("modules/demo/config.ss" .
           "(export Config)\n(def Base (dsl-json-layer \"./layer.txt\"))\n(.def (Config @ [Base]))\n")
          ("modules/demo/interface.ss" .
           "(import (only-in \"./types.ss\" DemoScopeContract) (only-in \"./config.ss\" Config))\n(export Demo)\n(.def Demo identity: 'demo tags: '(test) core: (.o scope-contract: DemoScopeContract exports: Config) features: (.o))\n")
          ;; Weak binding check: local definition shadows prelude dsl-json-layer cleanly.
          ("modules/shadowed/types.ss" .
           "(import (only-in :clan/poo/object .cc) (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (.cc (Record tag: (list String)) identity: 'shadowed/scope))\n")
          ("modules/shadowed/objects.ss" .
           "(export ShadowObj.)\n(.def ShadowObj. ok: #t)\n")
          ("modules/shadowed/config.ss" .
           "(export Config)\n(def (dsl-json-layer _x) \"local-shadow\")\n(.def Config tag: (dsl-json-layer 'ignored))\n")
          ("modules/shadowed/interface.ss" .
           "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n(export Shadowed)\n(.def Shadowed identity: 'shadowed tags: '(test) core: (.o scope-contract: ScopeContract exports: Config) features: (.o))\n"))
        (lambda (root)
          (def init-path (path-expand "init.ss" root))
          (def view (yuanxu-load-modules init-path))
          (check-equal? (.get view modules Modules demo raw) "v1")
          (check-equal? (.get view modules Modules shadowed tag) "local-shadow")
          ;; Contributor itself loads cleanly without self-cycle.
          (check-equal? (.get view modules Modules dsl kind) "dsl")
          ;; Editing the data file invalidates admission on the live view.
          (write-file (path-expand "modules/demo/layer.txt" root) "v2")
          (check-exception (.call view admit-current) error?)
          (def next (yuanxu-load-modules init-path))
          (check-equal? (.get next modules Modules demo raw) "v2"))))

    (yuanxu-test-case "unselected json-schema synthesizes zero prelude files and keeps config.ss isolated"
      (with-temp-package
        '(("init.ss" .
           "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n(yuanxu! :load-modules \"./modules\" mode: explicit mount: Modules (plain))\n")
          ("modules/plain/types.ss" .
           "(import (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (Record tag: (list String)))\n")
          ("modules/plain/objects.ss" .
           "(export PlainObj.)\n(.def PlainObj. ok: #t)\n")
          ("modules/plain/config.ss" .
           "(export Config)\n(.def Config tag: \"plain\")\n")
          ("modules/plain/interface.ss" .
           "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n(export Plain)\n(.def Plain identity: 'plain core: (.o scope-contract: ScopeContract exports: Config) features: (.o))\n"))
        (lambda (root)
          (def ctx (module-directory-context (path-expand "init.ss" root) (lambda _ #f)))
          (def collected (yuanxu-collect-context-role-preludes ctx))
          (def p (yuanxu-role-prelude-for-file (path-expand "modules/plain/config.ss" root) collected))
          (def m (yuanxu-role-prelude-metrics collected))
          (check-equal? p ':tao3k/yuanxu/module-system/source/module-prelude)
          (check-equal? (.ref m 'parsed) 0)
          (check-equal? (.ref m 'contributors) 0)
          (check-equal? (.ref m 'synthesized) 0))))

    (yuanxu-test-case "O(1) scaling: 10x growth in mode:auto modules keeps scanned/parsed/synthesized strictly constant"
      (def (run-auto-bench count)
        (let* ((auto-names (map (lambda (i) (string-append "auto-" (number->string i))) (iota count)))
               (auto-files (apply append (map make-dummy-module auto-names)))
               (dsl-files
                '(("dsl-window/dsl/types.ss" .
                   "(import (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (Record kind: (list String)))\n")
                  ("dsl-window/dsl/objects.ss" .
                   "(export DslObj.)\n(.def DslObj. ok: #t)\n")
                  ("dsl-window/dsl/dsl-proto.ss" .
                   "(export dsl-tag)\n(def (dsl-tag x) x)\n")
                  ("dsl-window/dsl/config.ss" .
                   "(export Config)\n(.def Config kind: \"dsl\")\n")
                  ("dsl-window/dsl/interface.ss" .
                   "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n(export Dsl)\n(.def Dsl identity: 'dsl tags: '(test) role-prelude: (.o config: '((only-in \"./dsl-proto.ss\" dsl-tag))) core: (.o scope-contract: ScopeContract exports: Config) features: (.o))\n")))
               (init-text
                "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n(yuanxu!\n  :load-modules \"./modules\" mode: auto mount: Modules\n  :load-modules \"./dsl-window\" mode: explicit mount: Dsl (dsl))\n"))
          (with-temp-package
            (cons (cons "init.ss" init-text) (append dsl-files auto-files))
            (lambda (root)
              (def ctx (module-directory-context (path-expand "init.ss" root) (lambda _ #f)))
              (def t0 (real-time))
              (def collected (yuanxu-collect-context-role-preludes ctx))
              (def t1 (real-time))
              (def resolved-paths
                (map (lambda (name)
                       (yuanxu-role-prelude-for-file
                         (path-expand (string-append "modules/" name "/config.ss") root)
                         collected))
                     auto-names))
              (def t2 (real-time))
              (def m (yuanxu-role-prelude-metrics collected))
              (check-equal? (.ref m 'scanned) 1)
              (check-equal? (.ref m 'parsed) 1)
              (check-equal? (.ref m 'contributors) 1)
              (check-equal? (.ref m 'synthesized) 1)
              (let (first-path (car resolved-paths))
                (check-equal? (yuanxu-synthesized-role-prelude-path? first-path) #t)
                (check-equal? (andmap (lambda (p) (equal? p first-path)) resolved-paths) #t))
              (check-equal? (yuanxu-role-prelude-for-file
                              (path-expand "modules/auto-0/types.ss" root) collected)
                            ':tao3k/yuanxu/module-system/source/module-prelude)
              (check-equal? (.ref (yuanxu-role-prelude-metrics collected) 'synthesized) 1)
              (displayln "ROLE-PRELUDE-O1-BENCH auto=" count
                         " scanned=" (.ref m 'scanned)
                         " parsed=" (.ref m 'parsed)
                         " contributors=" (.ref m 'contributors)
                         " synthesized=" (.ref m 'synthesized)
                         " collect-ms=" (* 1000.0 (- t1 t0))
                         " resolve-all-ms=" (* 1000.0 (- t2 t1)))))))
      (run-auto-bench 10)
      (run-auto-bench 100))

    (yuanxu-test-case "explicit window fast-path: linear O(S) byte scan with O(1) parsing/synthesis across N=10, 50, 100"
      (def (run-explicit-bench count)
        (let* ((names (map (lambda (i) (string-append "exp-" (number->string i))) (iota count)))
               (files (apply append (map make-dummy-module names)))
               (dsl-files
                '(("modules/dsl/types.ss" .
                   "(import (only-in :clan/poo/type Record String))\n(export ScopeContract)\n(def ScopeContract (Record kind: (list String)))\n")
                  ("modules/dsl/objects.ss" .
                   "(export DslObj.)\n(.def DslObj. ok: #t)\n")
                  ("modules/dsl/dsl-proto.ss" .
                   "(export dsl-tag)\n(def (dsl-tag x) x)\n")
                  ("modules/dsl/config.ss" .
                   "(export Config)\n(.def Config kind: \"dsl\")\n")
                  ("modules/dsl/interface.ss" .
                   "(import (only-in \"./types.ss\" ScopeContract) (only-in \"./config.ss\" Config))\n(export Dsl)\n(.def Dsl identity: 'dsl tags: '(test) role-prelude: (.o config: '((only-in \"./dsl-proto.ss\" dsl-tag))) core: (.o scope-contract: ScopeContract exports: Config) features: (.o))\n")))
               (explicit-rows (apply string-append (map (lambda (n) (string-append " (" n ")")) (cons "dsl" names))))
               (init-text
                (string-append
                 "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n"
                 "(yuanxu! :load-modules \"./modules\" mode: explicit mount: Modules" explicit-rows ")\n")))
          (with-temp-package
            (cons (cons "init.ss" init-text) (append dsl-files files))
            (lambda (root)
              (def ctx (module-directory-context (path-expand "init.ss" root) (lambda _ #f)
                         publication-prepares-source?: #t))
              (def t0 (real-time))
              (def collected (yuanxu-collect-context-role-preludes ctx))
              (def t1 (real-time))
              (def first-path (yuanxu-role-prelude-for-file (path-expand "modules/exp-0/config.ss" root) collected))
              (for-each (lambda (n)
                          (check-equal?
                            (yuanxu-role-prelude-for-file (path-expand (string-append "modules/" n "/config.ss") root) collected)
                            first-path))
                        names)
              (def t2 (real-time))
              (def m (yuanxu-role-prelude-metrics collected))
              (check-equal? (.ref m 'scanned) (+ count 1))
              (check-equal? (.ref m 'parsed) 1)
              (check-equal? (.ref m 'contributors) 1)
              (check-equal? (.ref m 'synthesized) 1)
              (displayln "ROLE-PRELUDE-EXPLICIT-FASTPATH explicit=" (+ count 1)
                         " scanned=" (.ref m 'scanned)
                         " parsed=" (.ref m 'parsed)
                         " synthesized=" (.ref m 'synthesized)
                         " collect-ms=" (* 1000.0 (- t1 t0))
                         " resolve-all-ms=" (* 1000.0 (- t2 t1)))))))
      (run-explicit-bench 10)
      (run-explicit-bench 50)
      (run-explicit-bench 100))))
