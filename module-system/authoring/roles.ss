;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: construct values from prototypes owned by explicit Type declarations.
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type validate)
        :tao3k/yuanxu/module-system/schema/relations
        :tao3k/yuanxu/module-system/types
        (only-in :tao3k/yuanxu/module-system/objects
                 SemanticModule. ModuleSourceRole. ModuleAuthoringProfile.
                 make-semantic-module))
(export SemanticModule. ModuleSourceRole.
        ModuleAuthoringProfile. ModuleAuthoringExecutor.
        TypesSourceRole. ObjectsSourceRole. FuncSourceRole. SyntaxSourceRole.
        ConfigSourceRole.
        InterfaceSourceRole. BuildSourceRole.
        SemanticModuleContract
        ModuleSourceRoleContract ModuleAuthoringProfileContract
        yuanxu-semantic-module
        make-default-module-authoring-profile
        yuanxu-default-module-authoring-profile)

;;; The executor stays a POO prototype.  CLOS specializes it through
;;; the explicit prototype bridge rather than requiring a duplicate class.
(def ModuleAuthoringExecutor.
  (.o identity: 'module-authoring/default-executor))

;;; admitted-form-classes names the top-level form classes (see
;;; authoring/form-classes.ss) that the role may contain; #f leaves the role
;;; unrestricted. form-class-mode is report (placement is advisory evidence)
;;; or enforce (a form outside the role's responsibility refuses admission).
;;; declared-form-classes maps a project declaration macro to the class of its
;;; expansion, so generators can be placed instead of escaping classification.
(def (yuanxu-module-source-role identity-value recommended-forms-value forbidden-slot-verbs-value forbidden-root-forms-value freedom-value
                                admitted-form-classes: (admitted-classes-value #f))
  (using ((identity-value : :symbol) (recommended-forms-value : :list) (forbidden-slot-verbs-value : :list) (forbidden-root-forms-value : :list) (freedom-value : :symbol))
    (validate ModuleSourceRoleContract
    (.o (:: @ ModuleSourceRole.)
        identity: identity-value
        admitted-form-classes: admitted-classes-value
        form-class-mode: 'report
        declared-form-classes: '()
        recommended-forms: recommended-forms-value
        forbidden-slot-verbs: forbidden-slot-verbs-value
        forbidden-root-forms: forbidden-root-forms-value
        recursive-root-forms?: #f
        forbidden-imports: '()
        forbidden-forms: '()
        forbid-raw-behavior-hooks?: #f
        forbid-raw-query-initializers?: #t
        repair-operators: '(? => =>.+ override)
        freedom: freedom-value))))

;;; Role Profiles state the default engineering envelope.  They intentionally
;;; admit ordinary Scheme helpers; the Contract rejects only competing public
;;; semantics, leaving algorithms and domain behavior open to the module owner.
(def TypesSourceRole.
  (yuanxu-module-source-role
   'types '(define-type def defstruct) '(add remove replace delete) '()
   'open-with-boundary-contracts
   admitted-form-classes:
   '(module-shell type-declaration type-value native-struct function value)))
(def ObjectsSourceRole.
  (yuanxu-module-source-role
   'objects '(.def .o .defgeneric defmethod) '(add remove replace delete) '()
   'open-runtime-poo
   admitted-form-classes: '(module-shell poo-declaration poo-value dispatch value)))
(def FuncSourceRole.
  (yuanxu-module-source-role
   'func '(def lambda) '(add remove replace delete) '()
   'open-pure-functions
   admitted-form-classes: '(module-shell function value)))
(def SyntaxSourceRole.
  (yuanxu-module-source-role
   'syntax '(defrules defsyntax) '(add remove replace delete) '()
   'open-module-macros
   admitted-form-classes: '(module-shell macro)))
(def ConfigSourceRole.
  (yuanxu-module-source-role
   'config '(def .new .def .o use-module)
   '(add remove replace delete)
   '(stage graph loop prove handoff provider runtime)
   'composition-only
   admitted-form-classes: '(module-shell poo-declaration poo-value value)))

(def InterfaceSourceRole.
  (yuanxu-module-source-role
   'interface '(import export .def .o) '(add remove replace delete) '()
   'module-assembly))

(def BuildSourceRole.
  (yuanxu-module-source-role
   'build '(import def .def .o) '(add remove replace delete) '()
   'build-publication-only))

(def (make-default-module-authoring-profile)
  ;; Internal construction stage. Source-policy getters must not capture the
  ;; temporary validation receipts of every child as enduring dependencies.
  ;; Each invocation still owns a fresh Profile and executor. The Interface
  ;; constructor validates this value before any role admission or expansion.
  (.o (:: @ ModuleAuthoringProfile.)
        executor: (.mix ModuleAuthoringExecutor.)
        types: TypesSourceRole.
        objects: ObjectsSourceRole.
        func: FuncSourceRole.
        syntax: SyntaxSourceRole.
        config: ConfigSourceRole.
        interface: InterfaceSourceRole.
        build: BuildSourceRole.))

(def (yuanxu-default-module-authoring-profile)
  ;; Public constructor retains immediate validation and checked-value identity.
  (validate ModuleAuthoringProfileContract
    (make-default-module-authoring-profile)))

;; : (-> ModuleIdentity imports: ModuleImports capabilities: ModuleCapabilities profiles: ModuleProfiles authoring: ModuleAuthoringProfile SemanticModule)
(def (yuanxu-semantic-module identity-value
                             imports: (imports-value (yuanxu-empty-imports))
                             capabilities: (capabilities-value (yuanxu-empty-capabilities))
                             profiles: (profiles-value (yuanxu-empty-profiles))
                             authoring: (authoring-value
                                         (yuanxu-default-module-authoring-profile)))
  (make-semantic-module identity-value authoring-value
                        imports: imports-value
                        capabilities: capabilities-value
                        profiles: profiles-value))
