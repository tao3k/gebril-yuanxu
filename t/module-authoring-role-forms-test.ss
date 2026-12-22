;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import (only-in :clan/poo/type Type. Record)
        (only-in :clan/poo/object .o .cc .get .ref)
        (only-in :std/io/tempfile make-temporary-file-name)
        (only-in :std/test test-suite check-equal? check-exception)
        (only-in :tao3k/yuanxu/observability/testing-case yuanxu-test-case)
        :tao3k/yuanxu/module-system/source/interface
        :tao3k/yuanxu/module-system/source/collection
        :tao3k/yuanxu/module-system/source/admission
        :tao3k/yuanxu/module-system/authoring/admission
        :tao3k/yuanxu/module-system/authoring/form-classes)
(export module-authoring-role-forms-test)

(def interface (yuanxu-module-interface "role-forms" (Record) '()))
(def (role name) (yuanxu-module-authoring-role interface name))
(def (codes diagnostics) (map (lambda (d) (.ref d 'code)) diagnostics))
(def (recommendations diagnostics) (map (lambda (d) (.ref d 'recommendation)) diagnostics))
(def (check-role name datums) (yuanxu-role-form-diagnostics interface (role name) datums))

(def (write-role root file text)
  (let (path (path-expand (string-append "modules/custom/example/" file) root))
    (create-directory* (path-directory path))
    (call-with-output-file (list path: path truncate: #t) (lambda (port) (display text port)))))
(def (remove-source path)
  (if (eq? (module-source-type path) 'directory)
    (begin (for-each (lambda (name) (remove-source (path-expand name path))) (directory-files path))
           (delete-directory path))
    (delete-file path)))
(def (with-module objects-text extra-files test)
  (let (root (make-temporary-file-name "module-role-forms-"))
    (dynamic-wind
     (lambda ()
       (write-role root "types.ss" "(def PublicContract 'contract)")
       (write-role root "objects.ss" objects-text)
       (write-role root "interface.ss"
                   "(import \"objects.ss\") (.def Published identity: 'custom/example) (export Published)")
       (for-each (lambda (entry) (write-role root (car entry) (cdr entry))) extra-files))
     (lambda () (test root))
     (lambda () (remove-source root)))))

;; The default policy with the objects (and func) role switched to enforce.
(def enforcing-policy
  (let* ((base-authoring (.get yuanxu-default-module-style-policy authoring)))
    (.o (:: @ yuanxu-default-module-style-policy)
        authoring:
        (.o (:: @ base-authoring)
            objects: (.cc (.ref base-authoring 'objects) form-class-mode: 'enforce)
            func: (.cc (.ref base-authoring 'func) form-class-mode: 'enforce)))))
(def (locate root policy)
  (let (collection (.cc (make-yuanxu-module-source-collection 'fixture 'test root "modules/custom")
                        style-policy: policy))
    (yuanxu-module-source-collection-locate collection '(custom . example))))
(def (refused-with? code thunk)
  (check-exception
   (thunk)
   (lambda (cause)
     (and (error? cause)
          (string-prefix? code (error-message cause))))))

(def module-authoring-role-forms-test
  (test-suite "Source roles own one responsibility each"
    (yuanxu-test-case "form classification is syntactic and covers every maintained role form"
      (def (class datum) (yuanxu-role-form-class datum))
      (check-equal? (class '(import :std/test)) 'module-shell)
      (check-equal? (class 'prelude:) 'module-shell)
      (check-equal? (class '(define-type (T @ Type.) a: 1)) 'type-declaration)
      (check-equal? (class '(defstruct point (x y))) 'native-struct)
      (check-equal? (class '(defrules r () ((_) 1))) 'macro)
      (check-equal? (class '(.defgeneric (g x) slot: .g)) 'dispatch)
      (check-equal? (class '(.def Parent a: 1)) 'poo-declaration)
      (check-equal? (class '(def (f x) x)) 'function)
      (check-equal? (class '(def f (lambda (x) x))) 'function)
      (check-equal? (class '(def Table '((a . 1)))) 'value)
      (check-equal? (class '(def Profile (.o name: 'a))) 'poo-value)
      (check-equal? (class '(def Config (.new/checked Contract a: 1))) 'poo-value)
      (check-equal? (class '(def Published (instantiate Contract Config))) 'poo-value)
      (check-equal? (class '(def Fields (Record a: [Symbol]))) 'type-value)
      (check-equal? (class '(def Scope (.cc ObjectContract. identity: 'x))) 'type-value)
      (check-equal? (class '(set! counter 1)) 'undeclared)
      (check-equal? (yuanxu-role-form-class '(defpoo-object-family X)
                                            '((defpoo-object-family . poo-declaration)))
                    'poo-declaration))
    (yuanxu-test-case "each stock role admits its responsibility and refuses the others"
      (check-equal? (check-role 'func '((def (f x) x) (def Table '((a . 1))))) '())
      (check-equal? (codes (check-role 'func '((.def Parent a: 1))))
                    '(role-form-outside-responsibility))
      (check-equal? (recommendations (check-role 'func '((.def Parent a: 1))))
                    '(move-form-to-objects-role))
      (check-equal? (check-role 'objects '((.def Parent a: 1) (def Profile (.o a: 1)))) '())
      (check-equal? (recommendations (check-role 'objects '((def (f x) x))))
                    '(move-form-to-func-role))
      (check-equal? (recommendations (check-role 'objects '((defrules r () ((_) 1)))))
                    '(move-form-to-syntax-role))
      (check-equal? (check-role 'types '((define-type (T @ Type.) a: 1)
                                         (def Fields (Record a: [Symbol])))) '())
      (check-equal? (recommendations (check-role 'types '((.def Parent a: 1))))
                    '(move-form-to-objects-role))
      (check-equal? (check-role 'syntax '((defrules r () ((_) 1)))) '())
      (check-equal? (recommendations (check-role 'syntax '((def (f x) x))))
                    '(move-form-to-func-role))
      (check-equal? (check-role 'config '((.def (Config @ Base) a: 1)
                                          (def Published (instantiate Contract Config)))) '())
      (check-equal? (recommendations (check-role 'config '((def (f x) x) (defrules r () ((_) 1)))))
                    '(move-form-to-func-role move-form-to-syntax-role)))
    (yuanxu-test-case "roles without admitted classes stay unrestricted"
      (check-equal? (check-role 'interface '((def (f x) x) (set! x 1))) '())
      (check-equal? (check-role 'build '((def (f x) x))) '()))
    (yuanxu-test-case "a project generator is placed by its declared class, not left unclassified"
      (def generator '(defpoo-object-family Family))
      (check-equal? (recommendations (check-role 'objects (list generator)))
                    '(declare-project-form-class))
      (def declared
        (.cc (role 'objects) declared-form-classes: '((defpoo-object-family . poo-declaration))))
      (check-equal? (yuanxu-role-form-diagnostics interface declared (list generator)) '())
      (def misplaced
        (.cc (role 'func) declared-form-classes: '((defpoo-object-family . poo-declaration))))
      (check-equal? (recommendations (yuanxu-role-form-diagnostics interface misplaced (list generator)))
                    '(move-form-to-objects-role)))
    (yuanxu-test-case "stock roles report placement and only an explicit mode enforces it"
      (check-equal? (yuanxu-role-form-class-mode (role 'objects)) 'report)
      (check-equal? (yuanxu-role-form-class-mode
                     (.cc (role 'objects) form-class-mode: 'enforce))
                    'enforce))
    (yuanxu-test-case "the function role has one canonical file name"
      (def func (role 'func))
      (check-equal? (yuanxu-role-file-diagnostics interface func (lambda (file) #f)) '())
      (check-equal? (yuanxu-role-file-diagnostics interface func (lambda (file) (string=? file "func.ss")))
                    '())
      (check-equal? (codes (yuanxu-role-file-diagnostics interface func
                             (lambda (file) (member file '("funs.ss" "funcs.ss")))))
                    '(role-file-noncanonical role-file-noncanonical)))
    (yuanxu-test-case "source admission reports by default and refuses under enforce"
      (with-module "(def (helper x) x)" '()
        (lambda (root)
          ;; Default stock mode is report: the misplaced function does not refuse.
          (check-equal? (length (locate root yuanxu-default-module-style-policy)) 1)
          (refused-with? "YUANXU-MODULE-E010" (lambda () (locate root enforcing-policy))))))
    (yuanxu-test-case "E007 matches this Module's own qualified role, not an unrelated same-named Module"
      (with-module "(import (only-in :other/pkg/modules/example/interface Other)) (def Defaults 'default)" '()
        (lambda (root)
          (check-equal? (length (locate root yuanxu-default-module-style-policy)) 1)))
      (with-module "(import (only-in :pkg/modules/custom/example/interface Own)) (def Defaults 'default)" '()
        (lambda (root)
          (refused-with? "YUANXU-MODULE-E007" (lambda () (locate root yuanxu-default-module-style-policy))))))
    (yuanxu-test-case "enforce admits a clean module and refuses a non-canonical function file"
      (with-module "(def Defaults 'default)" '()
        (lambda (root)
          (check-equal? (length (locate root enforcing-policy)) 1)))
      (with-module "(def Defaults 'default)" '(("funs.ss" . "(def (helper x) x)"))
        (lambda (root)
          (refused-with? "YUANXU-MODULE-E011" (lambda () (locate root enforcing-policy))))))))
