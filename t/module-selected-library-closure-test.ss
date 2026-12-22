;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import :std/test
        (only-in :std/io/tempfile call-with-temporary-directory)
        (only-in :clan/poo/object .get)
        (only-in :tao3k/yuanxu/module-system/building/source-closure package-library-spec/source-context)
        (only-in :tao3k/yuanxu/module-system/source/module-scan
                 scan-module-source-unit module-source-unit-deps
                 module-source-unit-identity module-source-unit-unknown-heads
                 module-source-unit-local-import-macro?)
        (only-in :tao3k/yuanxu/module-system/building/source-package register-module-build-source!)
        (only-in :tao3k/yuanxu/module-system/building/build-projection yuanxu-project-source-spec))
(export module-selected-library-closure-test)
(def (write-source path text)
  (create-directory* (path-directory path))
  (call-with-output-file (list path: path truncate: #t) (cut display text <>)))
(def (quoted value) (call-with-output-string (cut write value <>)))
(def module-selected-library-closure-test
  (test-suite "Selected package native library closure"
    (test-case "an ordinary facade preserves a selected foreign package dependency and its source guard"
      (call-with-temporary-directory "selected-library-"
        (lambda (directory)
          (def provider-id (string-append "closure-provider-" (symbol->string (gensym))))
          (def consumer-id (string-append "closure-consumer-" (symbol->string (gensym))))
          (def provider (path-expand provider-id directory))
          (def consumer (path-expand consumer-id directory))
          (def original-path (load-path))
          (add-load-path! directory)
          (with-unwind-protect
           (lambda ()
          (for-each
            (lambda (row)
              (def root (car row))
              (def name (cadr row))
              (def module (caddr row))
              (write-source (path-expand "gerbil.pkg" root)
                (string-append "(package: " name ")\n"))
              (write-source (path-expand (string-append "modules/" module "/types.ss") root)
                "(import (only-in :clan/poo/object object?) (only-in :clan/poo/type Type.)) (export Scope) (def Scope (.cc Type. identity: 'fixture .element?: object?))\n")
              (for-each
                (lambda (role)
                  (write-source (path-expand (string-append "modules/" module "/" role ".ss") root) "(export)\n"))
                '("objects" "config")))
            (list (list provider provider-id "service") (list consumer consumer-id "client")))
          (def helper (path-expand "helpers/value.ss" provider))
          (write-source helper "(export value) (def value 7)\n")
          (write-source (path-expand "helpers/unreached.ss" provider)
            "(error \"unreached source must not initialize\")\n")
          (write-source (path-expand "helpers/facade.ss" consumer)
            (string-append "(import (only-in :" provider-id "/helpers/value value)) (export facade-value) (def facade-value value)\n"))
          (write-source (path-expand "modules/service/interface.ss" provider)
            "(import :clan/poo/object (only-in \"./types.ss\" Scope)) (export Service) (.def Service identity: 'service core: (.o scope-contract: Scope exports: (.o value: 1)) features: (.o))\n")
          (write-source (path-expand "modules/client/interface.ss" consumer)
            "(import :clan/poo/object (only-in \"./types.ss\" Scope) (only-in \"../../helpers/facade.ss\" facade-value)) (export Client) (.def Client identity: 'client core: (.o scope-contract: Scope exports: (.o value: facade-value)) features: (.o))\n")
          (write-source (path-expand "modules/client/entry.ss" consumer)
            "(import (only-in \"../../helpers/facade.ss\" facade-value)) (export value) (def value facade-value)\n")
          (write-source (path-expand "modules/client/build.ss" consumer)
            "(import (only-in :clan/poo/object .def .o)) (export Build) (.def Build defbuild-script: (.o spec: '(\"entry\")))\n")
          (register-module-build-source! provider (string->symbol provider-id) add-load-path?: #f)
          (register-module-build-source! consumer (string->symbol consumer-id) add-load-path?: #f)
          (def init (path-expand "init.ss" consumer))
          (write-source init
            (string-append "(yuanxu! :load-modules " (quoted (path-expand "modules" provider))
              " mode: explicit mount: Provider (service) :load-modules \"./modules\" mode: explicit mount: Consumer (client))\n"))
          (def projection (yuanxu-project-source-spec init '() consumer init))
          (def targets
            (map (lambda (target) (if (string? target) target (cadr target)))
                 (.get projection std-make-spec)))
          (check-equal? (and (member (string-append provider-id "/helpers/value") targets) #t) #t)
          (check-equal? (and (member (string-append consumer-id "/helpers/facade") targets) #t) #t)
          (check-equal? (member (string-append provider-id "/helpers/unreached") targets) #f)
          ((.get projection admit-current))
          (write-source helper "(export value) (def value 9)\n")
          (check-exception ((.get projection admit-current)) error?))
           (lambda () (set-load-path! original-path))))))
    (test-case "diamond library closures invoke source-context at most once per context and share seen across demands"
      (call-with-temporary-directory "selected-diamond-"
        (lambda (directory)
          (def pkg-id (string-append "closure-diamond-" (symbol->string (gensym))))
          (def pkg-root (path-expand pkg-id directory))
          (def original-path (load-path))
          (add-load-path! directory)
          (with-unwind-protect
           (lambda ()
             (write-source (path-expand "gerbil.pkg" pkg-root)
               (string-append "(package: " pkg-id ")\n"))
             (write-source (path-expand "base.ss" pkg-root)
               "(export base-v) (def base-v 1)\n")
             (write-source (path-expand "left.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/base base-v)) (export left-v) (def left-v (+ base-v 1))\n"))
             (write-source (path-expand "right.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/base base-v)) (export right-v) (def right-v (+ base-v 2))\n"))
             (write-source (path-expand "top1.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/left left-v) (only-in :" pkg-id "/right right-v)) (export t1) (def t1 (+ left-v right-v))\n"))
             (write-source (path-expand "top2.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/left left-v) (only-in :" pkg-id "/right right-v)) (export t2) (def t2 (+ left-v right-v 1))\n"))
             (register-module-build-source! pkg-root (string->symbol pkg-id) add-load-path?: #f)
             (def seen (make-hash-table-eq))
             (def sc-calls (make-hash-table-eq))
             (def (counting-source-context ctx)
               (hash-put! sc-calls ctx (+ 1 (hash-ref sc-calls ctx 0)))
               ctx)
             (def first-targets
               (package-library-spec/source-context pkg-root (string->symbol pkg-id)
                 '("top1.ss") void counting-source-context seen: seen))
             (def second-targets
               (package-library-spec/source-context pkg-root (string->symbol pkg-id)
                 '("top2.ss") void counting-source-context seen: seen))
             ;; Every context in the diamond (including shared base/left/right) is
             ;; passed to source-context AT MOST ONCE across both calls.
             (hash-for-each
               (lambda (_ctx count) (check-equal? count 1))
               sc-calls)
             (check-equal? (and (member "base" first-targets) #t) #t)
             (check-equal? (and (member "left" first-targets) #t) #t)
             (check-equal? (and (member "right" first-targets) #t) #t)
             (check-equal? (and (member "top1" first-targets) #t) #t)
             (check-equal? second-targets '("top2")))
           (lambda () (set-load-path! original-path))))))
    (test-case "coalesced sibling Build targets and exe targets preserve full closure and source guards"
      (call-with-temporary-directory "selected-siblings-"
        (lambda (directory)
          (def pkg-id (string-append "closure-siblings-" (symbol->string (gensym))))
          (def pkg-root (path-expand pkg-id directory))
          (def original-path (load-path))
          (add-load-path! directory)
          (with-unwind-protect
           (lambda ()
             (write-source (path-expand "gerbil.pkg" pkg-root)
               (string-append "(package: " pkg-id ")\n"))
             (write-source (path-expand "modules/app/types.ss" pkg-root)
               "(import (only-in :clan/poo/object object?) (only-in :clan/poo/type Type.)) (export Scope) (def Scope (.cc Type. identity: 'fixture .element?: object?))\n")
             (for-each
               (lambda (role)
                 (write-source (path-expand (string-append "modules/app/" role ".ss") pkg-root) "(export)\n"))
               '("objects" "config"))
             (def shared-leaf (path-expand "shared/leaf.ss" pkg-root))
             (write-source shared-leaf "(export leaf-val) (def leaf-val 42)\n")
             (write-source (path-expand "shared/mid.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/shared/leaf leaf-val)) (export mid-val) (def mid-val leaf-val)\n"))
             (for-each
               (lambda (idx)
                 (def s (number->string idx))
                 (write-source (path-expand (string-append "modules/app/e" s ".ss") pkg-root)
                   (string-append "(import (only-in :" pkg-id "/shared/mid mid-val)) (export v" s ") (def v" s " (+ mid-val " s "))\n")))
               '(0 1 2 3 4 5))
             (write-source (path-expand "modules/app/cli.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/modules/app/e0 v0)) (export main) (def (main . _) v0)\n"))
             (write-source (path-expand "modules/app/interface.ss" pkg-root)
               "(import :clan/poo/object (only-in \"./types.ss\" Scope)) (export App) (.def App identity: 'app core: (.o scope-contract: Scope exports: (.o ok: #t)) features: (.o))\n")
             (write-source (path-expand "modules/app/build.ss" pkg-root)
               "(import (only-in :clan/poo/object .def .o)) (export Build) (.def Build defbuild-script: (.o spec: '(\"e0\" \"e1\" \"e2\" \"e3\" \"e4\" \"e5\" (exe: \"cli\" bin: \"app-cli\"))))\n")
             (register-module-build-source! pkg-root (string->symbol pkg-id) add-load-path?: #f)
             (def init (path-expand "init.ss" pkg-root))
             (write-source init
               "(yuanxu! :load-modules \"./modules\" mode: explicit mount: App (app))\n")
             (def projection (yuanxu-project-source-spec init '() pkg-root init))
             (def spec (.get projection std-make-spec))
             (def names (map (lambda (t) (if (string? t) t (cadr t))) spec))
             (for-each
               (lambda (expected)
                 (check-equal? (and (member expected names) #t) #t))
               '("shared/leaf" "shared/mid"
                 "modules/app/e0" "modules/app/e1" "modules/app/e2"
                 "modules/app/e3" "modules/app/e4" "modules/app/e5"
                 "modules/app/cli"))
             (check-equal? (and (ormap (lambda (t) (and (pair? t) (eq? (car t) exe:) (equal? (cadr t) "modules/app/cli"))) spec) #t) #t)
             ((.get projection admit-current))
             (write-source shared-leaf "(export leaf-val) (def leaf-val 99)\n")
             (check-exception ((.get projection admit-current)) error?))
           (lambda () (set-load-path! original-path))))))
    (test-case "static library closure discovers local imports without expanding module bodies"
      (call-with-temporary-directory "selected-static-noexpand-"
        (lambda (directory)
          (def pkg-id (string-append "closure-static-" (symbol->string (gensym))))
          (def pkg-root (path-expand pkg-id directory))
          (def marker (path-expand "expanded-marker" directory))
          (def original-path (load-path))
          (add-load-path! directory)
          (with-unwind-protect
           (lambda ()
             (write-source (path-expand "gerbil.pkg" pkg-root)
               (string-append "(package: " pkg-id ")\n"))
             (write-source (path-expand "modules/app/types.ss" pkg-root)
               "(import (only-in :clan/poo/object object?) (only-in :clan/poo/type Type.)) (export Scope) (def Scope (.cc Type. identity: 'fixture .element?: object?))\n")
             (for-each
               (lambda (role)
                 (write-source (path-expand (string-append "modules/app/" role ".ss") pkg-root) "(export)\n"))
               '("objects" "config"))
             (def leaf (path-expand "lib/leaf.ss" pkg-root))
             (write-source leaf "(export leaf-v) (def leaf-v 11)\n")
             (write-source (path-expand "lib/mid.ss" pkg-root)
               (string-append
                 "(import (only-in :" pkg-id "/lib/leaf leaf-v))\n"
                 "(export mid-v)\n"
                 "(begin-syntax (call-with-output-file " (quoted marker) " (lambda (p) (display \"x\" p))))\n"
                 "(def mid-v (+ leaf-v 1))\n"))
             (write-source (path-expand "modules/app/entry.ss" pkg-root)
               (string-append "(import (only-in :" pkg-id "/lib/mid mid-v)) (export entry-v) (def entry-v mid-v)\n"))
             (write-source (path-expand "modules/app/interface.ss" pkg-root)
               "(import :clan/poo/object (only-in \"./types.ss\" Scope)) (export App) (.def App identity: 'app core: (.o scope-contract: Scope exports: (.o ok: #t)) features: (.o))\n")
             (write-source (path-expand "modules/app/build.ss" pkg-root)
               "(import (only-in :clan/poo/object .def .o)) (export Build) (.def Build defbuild-script: (.o spec: '(\"entry\")))\n")
             (register-module-build-source! pkg-root (string->symbol pkg-id) add-load-path?: #f)
             (def init (path-expand "init.ss" pkg-root))
             (write-source init
               "(yuanxu! :load-modules \"./modules\" mode: explicit mount: App (app))\n")
             (def projection (yuanxu-project-source-spec init '() pkg-root init))
             (def names (map (lambda (t) (if (string? t) t (cadr t))) (.get projection std-make-spec)))
             (check-equal? (and (member "lib/leaf" names) #t) #t)
             (check-equal? (and (member "lib/mid" names) #t) #t)
             (check-equal? (and (member "modules/app/entry" names) #t) #t)
             ;; Static closure must NOT trigger begin-syntax expansion of uncompiled .ss bodies.
             (check-equal? (file-exists? marker) #f)
             ((.get projection admit-current))
             (write-source leaf "(export leaf-v) (def leaf-v 12)\n")
             (check-exception ((.get projection admit-current)) error?))
           (lambda () (set-load-path! original-path))))))
    (test-case "static library closure falls back to expansion for macro-generated imports"
      (call-with-temporary-directory "selected-macro-import-"
        (lambda (directory)
          (def pkg-id (string-append "closure-macro-" (symbol->string (gensym))))
          (def pkg-root (path-expand pkg-id directory))
          (def original-path (load-path))
          (add-load-path! directory)
          (with-unwind-protect
           (lambda ()
             (write-source (path-expand "gerbil.pkg" pkg-root)
               (string-append "(package: " pkg-id ")\n"))
             (write-source (path-expand "modules/app/types.ss" pkg-root)
               "(import (only-in :clan/poo/object object?) (only-in :clan/poo/type Type.)) (export Scope) (def Scope (.cc Type. identity: 'fixture .element?: object?))\n")
             (for-each
               (lambda (role)
                 (write-source (path-expand (string-append "modules/app/" role ".ss") pkg-root) "(export)\n"))
               '("objects" "config"))
             (def hidden (path-expand "lib/hidden.ss" pkg-root))
             (write-source hidden "(export hidden-v) (def hidden-v 77)\n")
             (write-source (path-expand "lib/import-macro.ss" pkg-root)
               (string-append
                 "(export pull-hidden!)\n"
                 "(defrules pull-hidden! () ((_ id sym) (begin (import (only-in :" pkg-id "/lib/hidden sym)) (def id sym))))\n"))
             (write-source (path-expand "modules/app/entry.ss" pkg-root)
               (string-append
                 "(import :" pkg-id "/lib/import-macro)\n"
                 "(pull-hidden! entry-v hidden-v)\n"
                 "(export entry-v)\n"))
             (write-source (path-expand "modules/app/interface.ss" pkg-root)
               "(import :clan/poo/object (only-in \"./types.ss\" Scope)) (export App) (.def App identity: 'app core: (.o scope-contract: Scope exports: (.o ok: #t)) features: (.o))\n")
             (write-source (path-expand "modules/app/build.ss" pkg-root)
               "(import (only-in :clan/poo/object .def .o)) (export Build) (.def Build defbuild-script: (.o spec: '(\"entry\")))\n")
             (register-module-build-source! pkg-root (string->symbol pkg-id) add-load-path?: #f)
             (def init (path-expand "init.ss" pkg-root))
             (write-source init
               "(yuanxu! :load-modules \"./modules\" mode: explicit mount: App (app))\n")
             (def projection (yuanxu-project-source-spec init '() pkg-root init))
             (def names (map (lambda (t) (if (string? t) t (cadr t))) (.get projection std-make-spec)))
             (check-equal? (and (member "lib/import-macro" names) #t) #t)
             (check-equal? (and (member "lib/hidden" names) #t) #t)
             (check-equal? (and (member "modules/app/entry" names) #t) #t)
             ((.get projection admit-current))
             (write-source hidden "(export hidden-v) (def hidden-v 88)\n")
             (check-exception ((.get projection admit-current)) error?))
           (lambda () (set-load-path! original-path))))))
    (test-case "SourceUnit lexical scanner handles comments, char literals, strings, cond-expand, and heredoc fallback"
      (call-with-temporary-directory "source-unit-scan-"
        (lambda (directory)
          (def pkg-id (string-append "scan-pkg-" (symbol->string (gensym))))
          (def pkg-root (path-expand pkg-id directory))
          (write-source (path-expand "gerbil.pkg" pkg-root)
            (string-append "(package: " pkg-id ")\n"))
          (def tricky (path-expand "tricky.ss" pkg-root))
          (write-source tricky
            (string-append
              "#| block comment with (import :fake/commented) and #| nested (import :fake/nested) |# |#\n"
              "#; (import :fake/datum-comment)\n"
              "; line comment (import :fake/line)\n"
              "(import (only-in :" pkg-id "/real-a a)\n"
              "        (rename-in \"./rel-b.ss\" (b b2)))\n"
              "(cond-expand (gambit (import :" pkg-id "/cond-yes)) (never-defined-feature (import :" pkg-id "/cond-no)))\n"
              "(export fn)\n"
              "(def (fn ch)\n"
              "  (def s \"(import :fake/in-string) \\\"escaped\\\"\")\n"
              "  (or (eqv? ch #\\() (eqv? ch #\\)) (eqv? ch #\\\") (eqv? ch #\\;) s))\n"))
          (def unit (scan-module-source-unit tricky))
          (check-equal? (module-source-unit-identity unit) (string->symbol (string-append pkg-id "/tricky")))
          (check-equal? (module-source-unit-unknown-heads unit) '())
          (check-equal? (module-source-unit-local-import-macro? unit) #f)
          (def deps (map (lambda (d) (vector-ref d 0)) (module-source-unit-deps unit)))
          (check-equal? (and (member (string->symbol (string-append ":" pkg-id "/real-a")) deps) #t) #t)
          (check-equal? (and (member (string->symbol (string-append ":" pkg-id "/cond-yes")) deps) #t) #t)
          (check-equal? (and (member (path-normalize (path-expand "rel-b.ss" pkg-root)) deps) #t) #t)
          (check-equal? (member ':fake/commented deps) #f)
          (check-equal? (member ':fake/nested deps) #f)
          (check-equal? (member ':fake/datum-comment deps) #f)
          (check-equal? (member ':fake/in-string deps) #f)
          (check-equal? (member (string->symbol (string-append ":" pkg-id "/cond-no")) deps) #f)
          ;; Heredoc syntax must trigger sound fallback to core-read-module/sexp.
          (def heredoc-file (path-expand "heredoc.ss" pkg-root))
          (write-source heredoc-file
            (string-append
              "(import :" pkg-id "/real-a)\n"
              "(export msg)\n"
              "(def msg #<<END\n(import :fake/heredoc)\nEND\n)\n"))
          (def hunit (scan-module-source-unit heredoc-file))
          (def hdeps (map (lambda (d) (vector-ref d 0)) (module-source-unit-deps hunit)))
          (check-equal? (module-source-unit-identity hunit) (string->symbol (string-append pkg-id "/heredoc")))
          (check-equal? (and (member (string->symbol (string-append ":" pkg-id "/real-a")) hdeps) #t) #t)
          (check-equal? (member ':fake/heredoc hdeps) #f))))))
