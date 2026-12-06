;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: placement diagnostics for the top-level forms of one source role.
;;; Invariant: forms are inert data. Classification is syntactic placement
;;; evidence; it never expands or evaluates a form and does not prove purity.

(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type validate)
        (only-in :std/list/list filter-map)
        (only-in :tao3k/yuanxu/module-system/source/interface yuanxu-module-interface-id)
        (only-in :tao3k/yuanxu/module-system/authoring/admission
                 ModuleAuthoringDiagnostic YuanxuModuleAuthoringDiagnostic))

(export yuanxu-role-form-class
        yuanxu-role-form-class-mode
        yuanxu-role-form-diagnostics
        yuanxu-role-file-diagnostics)

(def module-shell-heads
  '(import export declare include extern begin-foreign begin-annotation use-modules))
(def macro-heads
  '(defrules defrule defsyntax defsyntax-for-match defsyntax-case defsyntax-class
    define-syntax define-syntax-rule begin-syntax define-module-importer))
(def dispatch-heads '(.defgeneric defgeneric .defmethod defmethod .defmethod-bundle))
(def struct-heads '(defstruct defclass define-record-type))
(def binding-heads '(def define def* define-values defvalues))
(def function-expression-heads '(lambda case-lambda cut compose))
(def type-expression-heads
  '(Record Map List Enum Or Maybe MonomorphicObject OrFalse Tuple Pair Sum Union Exactly))
(def object-expression-heads
  '(.o .cc .mix .+ .new object<-alist object<-fun object<-hash))
(def admission-expression-heads '(.new/checked make-instance instantiate validate))
(def contract-markers '(Type. ObjectContract. YuanxuObjectContract. Record))

;;; Search a bounded prefix of the expression tree for a Type/Contract marker.
(def (mentions-contract-marker? datum (depth 4))
  (cond
   ((symbol? datum) (if (memq datum contract-markers) #t #f))
   ((and (pair? datum) (> depth 0))
    (or (mentions-contract-marker? (car datum) (- depth 1))
        (mentions-contract-marker? (cdr datum) (- depth 1))))
   (else #f)))

(def (value-expression-class expression)
  (cond
   ((not (and (pair? expression) (symbol? (car expression)))) 'value)
   ((memq (car expression) function-expression-heads) 'function)
   ((memq (car expression) type-expression-heads) 'type-value)
   ((memq (car expression) admission-expression-heads) 'poo-value)
   ((memq (car expression) object-expression-heads)
    (if (mentions-contract-marker? expression) 'type-value 'poo-value))
   ((eq? (car expression) '@method) 'poo-value)
   (else 'value)))

(def (binding-form-class datum)
  (let (target (and (pair? (cdr datum)) (cadr datum)))
    (cond
     ((pair? target) 'function)
     ((memq (car datum) '(define-values defvalues)) 'value)
     ((and (pair? (cdr datum)) (pair? (cddr datum)))
      (value-expression-class (caddr datum)))
     (else 'value))))

;; : (-> SchemeDatum (Alist Symbol Symbol) Symbol)
;;; Classes: module-shell, type-declaration, type-value, native-struct, macro,
;;; dispatch, poo-declaration, poo-value, function, value, or undeclared.
;;; `declared` maps a project declaration macro to the class of its expansion.
(def (yuanxu-role-form-class datum (declared '()))
  (cond
   ((not (pair? datum)) 'module-shell)
   ((not (symbol? (car datum))) 'undeclared)
   ((assq (car datum) declared) => cdr)
   ((memq (car datum) module-shell-heads) 'module-shell)
   ((eq? (car datum) 'define-type) 'type-declaration)
   ((memq (car datum) struct-heads) 'native-struct)
   ((memq (car datum) macro-heads) 'macro)
   ((memq (car datum) dispatch-heads) 'dispatch)
   ((eq? (car datum) '.def) 'poo-declaration)
   ((memq (car datum) binding-heads) (binding-form-class datum))
   (else 'undeclared)))

(def (class-home class)
  (case class
    ((function value) 'func)
    ((macro) 'syntax)
    ((type-declaration type-value native-struct) 'types)
    ((poo-declaration poo-value dispatch) 'objects)
    (else #f)))

(def (role-slot role slot default)
  (if (.slot? role slot) (.ref role slot) default))

;; : (-> RoleObject Symbol)
;;; report: placement is evidence only. enforce: source admission refuses it.
(def (yuanxu-role-form-class-mode role)
  (role-slot role 'form-class-mode 'report))

(def (form-diagnostic interface source-role class datum)
  (let (home (class-home class))
    (validate YuanxuModuleAuthoringDiagnostic
      (.o (:: @ ModuleAuthoringDiagnostic)
          module: (yuanxu-module-interface-id interface)
          role: (.ref source-role 'identity)
          code: 'role-form-outside-responsibility
          subject: (if (and (pair? datum) (symbol? (car datum))) (car datum) class)
          rule: 'role-owns-one-responsibility
          recommendation: (if home
                            (string->symbol
                             (string-append "move-form-to-" (symbol->string home) "-role"))
                            'declare-project-form-class)
          repair-operators: (.ref source-role 'repair-operators)
          freedom: (.ref source-role 'freedom)))))

;; : (-> Interface RoleObject (List SchemeDatum) (List Diagnostic))
;;; A role without admitted-form-classes is unrestricted.
(def (yuanxu-role-form-diagnostics interface source-role datums)
  (let (admitted (role-slot source-role 'admitted-form-classes #f))
    (if (not admitted)
      '()
      (let (declared (role-slot source-role 'declared-form-classes '()))
        (filter-map
         (lambda (datum)
           (let (class (yuanxu-role-form-class datum declared))
             (and (not (memq class admitted))
                  (form-diagnostic interface source-role class datum))))
         datums)))))

(def noncanonical-function-role-files '("funs.ss" "funcs.ss"))

;; : (-> Interface RoleObject (-> String Bool) (List Diagnostic))
;;; The function role has one file name, func.ss.
(def (yuanxu-role-file-diagnostics interface func-role present?)
  (filter-map
   (lambda (file)
     (and (present? file)
          (validate YuanxuModuleAuthoringDiagnostic
            (.o (:: @ ModuleAuthoringDiagnostic)
                module: (yuanxu-module-interface-id interface)
                role: (.ref func-role 'identity)
                code: 'role-file-noncanonical
                subject: (string->symbol file)
                rule: 'one-canonical-role-file-name
                recommendation: 'rename-to-func-ss
                repair-operators: (.ref func-role 'repair-operators)
                freedom: (.ref func-role 'freedom)))))
   noncanonical-function-role-files))
