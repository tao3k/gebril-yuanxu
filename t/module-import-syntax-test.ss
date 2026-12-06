;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

(import (only-in :std/test test-suite check-equal? check-exception)
        (only-in :std/io/tempfile call-with-temporary-directory)
        (only-in :std/make make)
        (only-in :clan/poo/object .get .ref)
        (only-in :gerbil/runtime/loader load-path set-load-path!)
        (only-in :gerbil/expander current-expander-context make-top-context eval-syntax)
        (only-in :tao3k/yuanxu/observability/testing-case yuanxu-test-case)
        (only-in :tao3k/yuanxu/module-system/interface yuanxu-load-modules)
        (only-in :tao3k/yuanxu/module-system/authoring/form-classes yuanxu-role-form-class)
        :tao3k/yuanxu/lang)
(export module-import-syntax-test)

(def (write-text path text)
  (create-directory* (path-directory path))
  (call-with-output-file (list path: path truncate: #t)
    (lambda (port) (display text port))))

(def (eval-module-snippet snippet)
  (parameterize ((current-expander-context (make-top-context)))
    (eval-syntax '(import :tao3k/yuanxu/lang))
    (eval-syntax snippet)))

(def (syntax-diagnostic-error? e)
  (let ((msg (with-catch (lambda (_) #f) (lambda () (error-message e)))))
    (and (string? msg)
         (or (string-prefix? "use-modules " msg)
             (string-prefix? "define-module-importer " msg)))))

(def module-import-syntax-test
  (test-suite "Compile-time O(k) short cross-module import syntax"
    (yuanxu-test-case "form-classes recognizes use-modules as module-shell and define-module-importer as macro"
      (check-equal? (yuanxu-role-form-class '(use-modules :demo/modules (alpha func: f)))
                    'module-shell)
      (check-equal? (yuanxu-role-form-class '(define-module-importer use-demo :demo/modules))
                    'macro))

    (yuanxu-test-case "direct use-modules, define-module-importer, and O(k) isolation against broken sibling"
      (call-with-temporary-directory "module-import-syntax"
        (lambda (root)
          (def pkg (symbol->string (gensym 'demo-import-pkg-)))
          (def pkg-root (string-append ":" pkg "/modules"))
          (def lib (path-expand "lib" root))
          (write-text (path-expand "gerbil.pkg" root)
            (string-append "(package: " pkg ")\n"))
          (write-text (path-expand "modules/alpha/types.ss" root)
            "(export alpha-tag)\n(def alpha-tag 'alpha-type)\n")
          (write-text (path-expand "modules/alpha/func.ss" root)
            "(export alpha-add alpha-secret)\n(def (alpha-add x) (+ x 10))\n(def alpha-secret 999)\n")
          (write-text (path-expand "modules/alpha/interface.ss" root)
            "(import (only-in :clan/poo/object .def .o) \"./func.ss\")\n(export Alpha)\n(.def Alpha add: alpha-add)\n")
          (write-text (path-expand "modules/nested/beta/func.ss" root)
            "(export beta-mul)\n(def (beta-mul x) (* x 3))\n")
          ;; Deliberately broken sibling module; O(k) expansion must never load or compile it.
          (write-text (path-expand "modules/broken/func.ss" root)
            "(this-is-uncompilable-syntax (\n")
          ;; Package-local importer alias defined with define-module-importer.
          (write-text (path-expand "modules/use.ss" root)
            (string-append
             "(import (only-in :tao3k/yuanxu/lang define-module-importer))\n"
             "(export use-demo-modules)\n"
             "(define-module-importer use-demo-modules " pkg-root ")\n"))
          ;; Consumer 1: uses direct use-modules with default interface, grouped roles, and nested path.
          (write-text (path-expand "consumer-direct.ss" root)
            (string-append
             "(import (only-in :clan/poo/object .ref)\n"
             "        (only-in :tao3k/yuanxu/lang use-modules))\n"
             "(use-modules " pkg-root "\n"
             "  (alpha Alpha)\n"
             "  (alpha (types: alpha-tag) (func: alpha-add))\n"
             "  (nested/beta func: beta-mul))\n"
             "(export direct-result)\n"
             "(def (direct-result n)\n"
             "  (list alpha-tag (alpha-add n) ((.ref Alpha 'add) n) (beta-mul n)))\n"))
          ;; Consumer 2: imports ONLY use-demo-modules (never imports use-modules directly),
          ;; exercising both only-in and full-role '*' hygiene.
          (write-text (path-expand "consumer-alias.ss" root)
            (string-append
             "(import :" pkg "/modules/use)\n"
             "(use-demo-modules\n"
             "  (alpha func: *)\n"
             "  (nested/beta (func: beta-mul)))\n"
             "(export alias-result)\n"
             "(def (alias-result n) (list (alpha-add n) alpha-secret (beta-mul n)))\n"))
          (def previous (load-path))
          (dynamic-wind
            void
            (lambda ()
              (make '("modules/alpha/types"
                      "modules/alpha/func"
                      "modules/alpha/interface"
                      "modules/nested/beta/func"
                      "modules/use"
                      "consumer-direct"
                      "consumer-alias")
                    srcdir: root libdir: lib prefix: pkg optimize: #f parallelize: #f)
              (set-load-path! (cons lib previous))
              (parameterize ((current-expander-context (make-top-context)))
                (eval-syntax `(import ,(string->symbol (string-append ":" pkg "/consumer-direct"))))
                (eval-syntax `(import ,(string->symbol (string-append ":" pkg "/consumer-alias"))))
                (check-equal? (eval-syntax '(direct-result 5)) '(alpha-type 15 15 15))
                (check-equal? (eval-syntax '(alias-result 4)) '(14 999 12))))
            (lambda () (set-load-path! previous))))))

    (yuanxu-test-case "module-prelude provides use-modules automatically inside Yuanxu-loaded roles"
      (call-with-temporary-directory "module-import-prelude"
        (lambda (root)
          (def pkg (symbol->string (gensym 'prelude-import-pkg-)))
          (def pkg-root (string-append ":" pkg "/modules"))
          (write-text (path-expand "gerbil.pkg" root)
            (string-append "(package: " pkg ")\n"))
          (write-text (path-expand "init.ss" root)
            "(import (only-in :tao3k/yuanxu/lang yuanxu!))\n(yuanxu! :load-modules \"./modules\" mode: auto mount: Modules)\n")
          (write-text (path-expand "modules/provider/types.ss" root)
            "(import (only-in :clan/poo/object .cc) (only-in :clan/poo/type Record String))\n(export ProviderScope)\n(def ProviderScope (.cc (Record base: (list String)) identity: 'provider/scope))\n")
          (write-text (path-expand "modules/provider/objects.ss" root)
            "(export ProviderObj.)\n(.def ProviderObj. ok: #t)\n")
          (write-text (path-expand "modules/provider/config.ss" root)
            "(export ProviderConfig)\n(.def ProviderConfig tag: 'provider)\n")
          (write-text (path-expand "modules/provider/func.ss" root)
            "(export provider-base)\n(def provider-base \"hello\")\n")
          (write-text (path-expand "modules/provider/interface.ss" root)
            "(import (only-in \"./types.ss\" ProviderScope) (only-in \"./func.ss\" provider-base))\n(export Provider)\n(.def Provider identity: 'provider tags: '(test) core: (.o scope-contract: ProviderScope exports: (.o base: provider-base)) features: (.o))\n")
          (write-text (path-expand "modules/consumer/types.ss" root)
            "(import (only-in :clan/poo/object .cc) (only-in :clan/poo/type Record String))\n(export ConsumerScope)\n(def ConsumerScope (.cc (Record answer: (list String)) identity: 'consumer/scope))\n")
          (write-text (path-expand "modules/consumer/objects.ss" root)
            "(export ConsumerObj.)\n(.def ConsumerObj. ok: #t)\n")
          (write-text (path-expand "modules/consumer/config.ss" root)
            "(export ConsumerConfig)\n(.def ConsumerConfig tag: 'consumer)\n")
          ;; Zero explicit import of use-modules: provided O(1) by module-prelude.
          (write-text (path-expand "modules/consumer/func.ss" root)
            (string-append
             "(use-modules " pkg-root " (provider func: provider-base))\n"
             "(export consumer-answer)\n"
             "(def consumer-answer (string-append provider-base \"-world\"))\n"))
          (write-text (path-expand "modules/consumer/interface.ss" root)
            "(import (only-in \"./types.ss\" ConsumerScope) (only-in \"./func.ss\" consumer-answer))\n(export Consumer)\n(.def Consumer identity: 'consumer tags: '(test) core: (.o scope-contract: ConsumerScope exports: (.o answer: consumer-answer)) features: (.o))\n")
          (def view (yuanxu-load-modules (path-expand "init.ss" root)))
          (check-equal? (.get view modules Modules consumer answer) "hello-world"))))

    (yuanxu-test-case "adversarial negative cases fail closed at syntax expansion time"
      (for-each
       (lambda (bad-form)
         (check-exception (eval-module-snippet bad-form) syntax-diagnostic-error?))
       '((use-modules :demo/modules)
         (use-modules demo/modules (alpha f))
         (use-modules :demo/../evil (alpha f))
         (use-modules :demo/modules/ (alpha f))
         (use-modules :demo/modules (../escape f))
         (use-modules :demo/modules (:abs f))
         (use-modules :demo/modules (alpha))
         (use-modules :demo/modules (alpha func:))
         (use-modules :demo/modules (alpha func: * extra))
         (use-modules :demo/modules (alpha func: 123))
         (use-modules :demo/modules (alpha (not-a-kw f)))
         (define-module-importer bad-root demo/no-colon))))))
