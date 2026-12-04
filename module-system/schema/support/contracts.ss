;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: field, contribution, and transformer contracts for module objects.

(import (runtime: :gerbil/core)
        (runtime: :clan/poo/object)
        (only-in :clan/poo/type Any Bool Object Type element? raise-type-error List String Symbol)
        (only-in :clan/poo/mop .defgeneric)
        (only-in :tao3k/yuanxu/types/contracts yuanxu-predicate-type)
        :tao3k/yuanxu/graph/interface)

(export yuanxu-module-object-kind
        yuanxu-module-field-contract-kind
        yuanxu-module-field-contribution-kind
        yuanxu-module-transformer-contract-kind
        yuanxu-module-field-resolution-result-kind
        yuanxu-module-objects-root-identity
        yuanxu-module-object-kind?
        yuanxu-module-alist?
        YuanxuModuleAnyType
        YuanxuModuleListType
        YuanxuModuleMapType
        YuanxuModuleAlistType
        YuanxuModuleSymbolType
        YuanxuModuleStringType
        YuanxuModuleBooleanType
        YuanxuModuleObjectType
        YuanxuModuleNodeType
        yuanxu-module-list-type
        yuanxu-module-value-type?
        yuanxu-module-value-type-kind
        yuanxu-module-value-type-accepts?
        yuanxu-module-field-contract
        yuanxu-module-field-contract?
        yuanxu-module-field-contract-identity
        yuanxu-module-field-contract-value-type
        yuanxu-module-field-contract-merge
        yuanxu-module-field-contract-default
        yuanxu-module-field-contract-metadata
        yuanxu-module-field-contract-accepts?
        yuanxu-module-field-contract-with-merge
        yuanxu-module-field-contribution-prototype
        yuanxu-module-field-contribution
        yuanxu-module-field-contribution?
        yuanxu-module-field-contribution-target
        yuanxu-module-field-contribution-field
        yuanxu-module-field-contribution-value
        yuanxu-module-field-contribution-field-contract?
        yuanxu-module-field-contribution-field-value-type
        yuanxu-module-field-contribution-field-identity
        yuanxu-module-field-contribution-merge
        yuanxu-module-field-contribution-valid?
        yuanxu-module-field-contribution-operation
        yuanxu-module-field-contribution->extension
        yuanxu-module-field-contributions->extensions
        yuanxu-module-transformer-contract
        yuanxu-module-transformer-contract?
        yuanxu-module-transformer-contract-identity
        yuanxu-module-transformer-contract-merge
        yuanxu-module-transformer-contract-input-type
        yuanxu-module-transformer-contract-argument-type
        yuanxu-module-transformer-contract-output-type
        yuanxu-module-transformer-contract-idempotent?
        yuanxu-module-transformer-contract-identity-key
        yuanxu-module-transformer-contract-metadata
        yuanxu-module-transformer-list-append-contract
        yuanxu-module-transformer-list-remove-contract
        yuanxu-module-transformer-map-set-contract
        yuanxu-module-transformer-type-compatible?
        yuanxu-module-transformer-diagnostic
        yuanxu-module-transformer-contract-diagnostics
        yuanxu-module-transformer-contract-valid?
        yuanxu-module-transformer-field-contribution)

;; | PooModuleObjectKindId = String
(def yuanxu-module-object-kind "yuanxu.modules.object.v1")
;; : PooModuleFieldContractKindId
;; | PooModuleFieldContractKindId = String
(def yuanxu-module-field-contract-kind "yuanxu.modules.field-contract.v1")
;; : PooModuleFieldContributionKindId
;; | PooModuleFieldContributionKindId = String
(def yuanxu-module-field-contribution-kind "yuanxu.modules.field-contribution.v1")
;; : PooModuleTransformerContractKindId
;; | PooModuleTransformerContractKindId = String
(def yuanxu-module-transformer-contract-kind "yuanxu.modules.transformer-contract.v1")
;; : PooModuleFieldResolutionResultKindId
;; | PooModuleFieldResolutionResultKindId = String
(def yuanxu-module-field-resolution-result-kind "yuanxu.modules.field-resolution-result.v1")
;; : PooModuleObjectsRootIdentity
;; | PooModuleObjectsRootIdentity = Symbol
(def yuanxu-module-objects-root-identity 'objects)

(def (yuanxu-module-object-kind? value kind) => :boolean
  (if (and (object? value) (equal? (.ref value 'kind) kind)) #t #f))

;; | PooModuleAlistCandidate = (U Null Pair)
(def (yuanxu-module-alist? value) => :boolean
  (cond ((null? value) #t)
        ((and (pair? value) (pair? (car value)))
         (yuanxu-module-alist? (cdr value)))
        (else #f)))

;;; Module field types are gerbil-poo Type descriptors.  The symbol in
;;; `module-value-kind` is a report-only projection; Type owns semantic
;;; dispatch and admission.
(def (yuanxu-module-value-type base-type kind)
  (using ((base-type :~ object?) (kind : :symbol))
    (.cc base-type
       'module-value-kind kind
       'sexp kind)))

(def YuanxuModuleAnyType
  (yuanxu-module-value-type Any 'Any))
(def (yuanxu-module-list-type (element-type :~ object?))
  (yuanxu-module-value-type (List element-type) 'List))
(def YuanxuModuleListType
  (yuanxu-module-list-type Any))
(def YuanxuModuleMapType
  (yuanxu-module-value-type
   (yuanxu-predicate-type 'YuanxuModuleMap yuanxu-module-alist?)
   'Map))
(def YuanxuModuleAlistType
  (yuanxu-module-value-type
   (yuanxu-predicate-type 'YuanxuModuleAlist yuanxu-module-alist?)
   'Alist))
(def YuanxuModuleSymbolType
  (yuanxu-module-value-type Symbol 'Symbol))
(def YuanxuModuleStringType
  (yuanxu-module-value-type String 'String))
(def YuanxuModuleBooleanType
  (yuanxu-module-value-type Bool 'Boolean))
(def YuanxuModuleObjectType
  (yuanxu-module-value-type Object 'Object))
(def YuanxuModuleNodeType
  (yuanxu-module-value-type
   (yuanxu-predicate-type 'YuanxuModuleNode
                            yuanxu-graph?)
   'Node))

(def (yuanxu-module-value-type? value-type) => :boolean
  (if (and (element? Type value-type)
           (.slot? value-type 'module-value-kind)
           (symbol? (.ref value-type 'module-value-kind)))
    #t #f))

(def (yuanxu-module-value-type-kind value-type)
  (unless (yuanxu-module-value-type? value-type)
    (raise-type-error Type value-type))
  (.ref value-type 'module-value-kind))

(def (yuanxu-module-value-type-accepts? value-type value) => :boolean
  (if (and (yuanxu-module-value-type? value-type)
           (element? value-type value))
    #t #f))

;;; Field contracts translate object-level C4 inheritance into merge operations
;;; without hardcoding backend-specific fields in the module system.
(def (yuanxu-module-field-contract (identity : :symbol) value-type merge default metadata)
  (unless (yuanxu-module-value-type? value-type)
    (raise-type-error Type value-type))
  (let ((identity-value identity)
        (value-type-value value-type)
        (merge-value merge)
        (default-value default)
        (metadata-value metadata))
    (.o kind: yuanxu-module-field-contract-kind
        identity: identity-value
        value-type: value-type-value
        merge: merge-value
        default: default-value
        metadata: metadata-value)))

(def (yuanxu-module-field-contract? value) => :boolean
  (yuanxu-module-object-kind? value yuanxu-module-field-contract-kind))

(def (yuanxu-module-field-contract-identity (field :~ object?)) (.ref field 'identity))
(def (yuanxu-module-field-contract-value-type (field :~ object?)) (.ref field 'value-type))
(def (yuanxu-module-field-contract-merge (field :~ object?)) (.ref field 'merge))
(def (yuanxu-module-field-contract-default (field :~ object?)) (.ref field 'default))
(def (yuanxu-module-field-contract-metadata (field :~ object?)) (.ref field 'metadata))

;;; Value-kind checks are intentionally shallow; object-specific transformer
;;; contracts can refine this before an extension operation is projected.
(def (yuanxu-module-field-contract-accepts? (field :~ object?) value) => :boolean
  (yuanxu-module-value-type-accepts?
   (yuanxu-module-field-contract-value-type field)
   value))

(def (yuanxu-module-field-contract-with-merge (field :~ object?) (merge : :symbol))
  (yuanxu-module-field-contract
   (yuanxu-module-field-contract-identity field)
   (yuanxu-module-field-contract-value-type field)
   merge
   (yuanxu-module-field-contract-default field)
   (yuanxu-module-field-contract-metadata field)))

;;; The contribution prototype owns derived extension behavior.  Concrete
;;; contributions refine this POO value with constant defaults; no
;;; positional record or compatibility representation participates in dispatch.
(def yuanxu-module-field-contribution-prototype
  (.o (:: self)
      kind: yuanxu-module-field-contribution-kind
      (.operation
       (yuanxu-module-field-operation
        (.ref self 'field-identity)
        (.ref self 'field-merge)
        (.ref self 'value)))))

;;; Field contributions are object-aware extension requests: the field decides
;;; merge behavior while the contribution carries target and value.
(def (yuanxu-module-field-contribution (target : :symbol) field value)
  (let* ((target-value target)
         (field-value field)
         (value-value value)
         (field-contract? (yuanxu-module-field-contract? field-value))
         (field-identity-value
          (if field-contract?
            (yuanxu-module-field-contract-identity field-value)
            field-value))
         (field-merge-value
          (if field-contract?
            (yuanxu-module-field-contract-merge field-value)
            'override))
         (field-value-type-value
          (if field-contract?
            (yuanxu-module-field-contract-value-type field-value)
            YuanxuModuleAnyType)))
    (.mix yuanxu-module-field-contribution-prototype
      defaults: (list
                 (cons 'target target-value)
                 (cons 'field field-value)
                 (cons 'value value-value)
                 (cons 'field-identity field-identity-value)
                 (cons 'field-merge field-merge-value)
                 (cons 'field-value-type field-value-type-value)
                 (cons 'field-contract? field-contract?)))))

(def (yuanxu-module-field-contribution? value) => :boolean
  (yuanxu-module-object-kind? value yuanxu-module-field-contribution-kind))

;;; Boundary: module field contribution target is the policy-visible edge for
;;; module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-target (contribution :~ object?))
  (.ref contribution 'target))
;;; Boundary: module field contribution field is the policy-visible edge for
;;; module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-field (contribution :~ object?))
  (.ref contribution 'field))
;;; Boundary: module field contribution value is the policy-visible edge for
;;; module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-value (contribution :~ object?))
  (.ref contribution 'value))
;;; Boundary: module field contribution field contract predicate is the policy-
;;; visible edge for module-system, object, core behavior, keeping validation,
;;; lookup, or projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-field-contract? contribution) => :boolean
  (if (.ref contribution 'field-contract?) #t #f))
;;; Boundary: module field contribution field value kind is the policy-visible
;;; edge for module-system, object, core behavior, keeping validation, lookup,
;;; or projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-field-value-type (contribution :~ object?))
  (.ref contribution 'field-value-type))

;;; Boundary: module field contribution field identity is the policy-visible
;;; edge for module-system, object, core behavior, keeping validation, lookup,
;;; or projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-field-identity (contribution :~ object?))
  (.ref contribution 'field-identity))

;;; Boundary: module field contribution merge is the policy-visible edge for
;;; module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution-merge (contribution :~ object?))
  (.ref contribution 'field-merge))

(def (yuanxu-module-field-contribution-valid? contribution) => :boolean
  (if (or (not (yuanxu-module-field-contribution-field-contract? contribution))
          (yuanxu-module-value-type-accepts?
           (yuanxu-module-field-contribution-field-value-type contribution)
           (yuanxu-module-field-contribution-value contribution)))
    #t #f))

;;; Field merge names are interpreted once behind the prototype method.  The
;;; contribution-to-extension path dispatches through POO slots.
(def (yuanxu-module-field-operation field-identity merge value)
  (using ((field-identity : :symbol) (merge : :symbol))
    (cond
   ((eq? merge 'override)
    (yuanxu-graph-slot-override field-identity value))
   ((eq? merge 'append)
    (yuanxu-graph-slot-append field-identity value))
   ((eq? merge 'prepend)
    (yuanxu-graph-slot-prepend field-identity value))
   ((eq? merge 'remove)
    (yuanxu-graph-slot-remove field-identity value))
   ((eq? merge 'node-extend)
    (yuanxu-graph-node-extend value))
   ((eq? merge 'node-remove)
    (yuanxu-graph-node-remove value))
   (else
    (yuanxu-graph-slot-override field-identity value)))))

;;; Runtime generic dispatch lets refined contribution prototypes replace the
;;; projection without extending this owner with another representation case.
;; : (-> PooModuleFieldContribution PooGraphOperation)
(.defgeneric (yuanxu-module-field-contribution-operation contribution)
  slot: .operation)

;;; Boundary: module field contribution to extension is the policy-visible edge
;;; for module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-field-contribution->extension (contribution :~ object?))
  (if (yuanxu-module-field-contribution-valid? contribution)
    (yuanxu-graph-contribution
     (yuanxu-module-field-contribution-target contribution)
     (list (yuanxu-module-field-contribution-operation contribution)))
      (error "Yuanxu module field contribution violates its POO contract"
             contribution)))

;;; Field contribution projection is a map because validation happens at each
;;; contribution boundary before the generic extension graph sees operations.
(def (yuanxu-module-field-contributions->extensions (contributions : :list))
  (map yuanxu-module-field-contribution->extension contributions))

;;; Transformer contracts are object-owned wrappers around standard
;;; list/map-shaped operations. They validate user or agent repair payloads
;;; before those payloads become ordinary field contributions.
(def (yuanxu-module-transformer-contract (identity : :symbol)
                                           (merge : :symbol)
                                           input-type
                                           argument-type
                                           output-type
                                           (idempotent? : :boolean)
                                           identity-key
                                           metadata)
  (for-each
   (lambda (value-type)
     (unless (yuanxu-module-value-type? value-type)
       (raise-type-error Type value-type)))
   (list input-type argument-type output-type))
  (let ((identity-value identity)
        (merge-value merge)
        (input-type-value input-type)
        (argument-type-value argument-type)
        (output-type-value output-type)
        (idempotent-value idempotent?)
        (identity-key-value identity-key)
        (metadata-value metadata))
    (.o kind: yuanxu-module-transformer-contract-kind
        identity: identity-value
        merge: merge-value
        input-type: input-type-value
        argument-type: argument-type-value
        output-type: output-type-value
        idempotent?: idempotent-value
        identity-key: identity-key-value
        metadata: metadata-value)))

(def (yuanxu-module-transformer-contract? value) => :boolean
  (yuanxu-module-object-kind? value yuanxu-module-transformer-contract-kind))

(def (yuanxu-module-transformer-contract-identity (transformer :~ object?))
  (.ref transformer 'identity))
(def (yuanxu-module-transformer-contract-merge (transformer :~ object?))
  (.ref transformer 'merge))
(def (yuanxu-module-transformer-contract-input-type (transformer :~ object?))
  (.ref transformer 'input-type))
(def (yuanxu-module-transformer-contract-argument-type (transformer :~ object?))
  (.ref transformer 'argument-type))
(def (yuanxu-module-transformer-contract-output-type (transformer :~ object?))
  (.ref transformer 'output-type))
(def (yuanxu-module-transformer-contract-idempotent? transformer) => :boolean
  (if (.ref transformer 'idempotent?) #t #f))
(def (yuanxu-module-transformer-contract-identity-key (transformer :~ object?))
  (.ref transformer 'identity-key))
(def (yuanxu-module-transformer-contract-metadata (transformer :~ object?))
  (.ref transformer 'metadata))

;; : PooModuleTransformerContract
(def yuanxu-module-transformer-list-append-contract
  (yuanxu-module-transformer-contract
   'list.append
   'append
   YuanxuModuleListType
   YuanxuModuleListType
   YuanxuModuleListType
   #t
   #f
   '((scope . object-core) (standard-library-shape . list.append))))

;; : PooModuleTransformerContract
(def yuanxu-module-transformer-list-remove-contract
  (yuanxu-module-transformer-contract
   'list.remove
   'remove
   YuanxuModuleListType
   YuanxuModuleListType
   YuanxuModuleListType
   #t
   #f
   '((scope . object-core) (standard-library-shape . list.remove))))

;; : PooModuleTransformerContract
(def yuanxu-module-transformer-map-set-contract
  (yuanxu-module-transformer-contract
   'map.set
   'override
   YuanxuModuleMapType
   YuanxuModuleMapType
   YuanxuModuleMapType
   #t
   #f
   '((scope . object-core) (standard-library-shape . map.set))))

(def (yuanxu-module-transformer-type-compatible? expected actual) => :boolean
  (if (or (eq? expected YuanxuModuleAnyType)
          (eq? actual YuanxuModuleAnyType)
          (eq? expected actual)
          (and (eq? expected YuanxuModuleMapType)
               (eq? actual YuanxuModuleAlistType))
          (and (eq? expected YuanxuModuleAlistType)
               (eq? actual YuanxuModuleMapType)))
    #t #f))

(def (yuanxu-module-transformer-diagnostic (code : :symbol) (transformer :~ object?))
  (string-append
   "transformer:"
   (symbol->string (yuanxu-module-transformer-contract-identity transformer))
   ":"
   (symbol->string code)))

;;; Boundary: module transformer contract diagnostics is the policy-visible
;;; edge for module-system, object, core behavior, keeping validation, lookup,
;;; or projection responsibilities centralized for callers.
(def (yuanxu-module-transformer-contract-diagnostics (transformer :~ object?) (field :~ object?) value)
  (append
   (if (yuanxu-module-transformer-type-compatible?
        (yuanxu-module-transformer-contract-input-type transformer)
        (yuanxu-module-field-contract-value-type field))
     '()
     (list (yuanxu-module-transformer-diagnostic
            'field-kind-mismatch
            transformer)))
   (if (yuanxu-module-value-type-accepts?
        (yuanxu-module-transformer-contract-argument-type transformer)
        value)
     '()
     (list (yuanxu-module-transformer-diagnostic
            'argument-kind-mismatch
            transformer)))))

(def (yuanxu-module-transformer-contract-valid? (transformer :~ object?) (field :~ object?) value) => :boolean
  (if (null? (yuanxu-module-transformer-contract-diagnostics
              transformer
              field
              value))
    #t #f))

;;; Boundary: module transformer field contribution is the policy-visible edge
;;; for module-system, object, core behavior, keeping validation, lookup, or
;;; projection responsibilities centralized for callers.
(def (yuanxu-module-transformer-field-contribution (target : :symbol) (field :~ object?) (transformer :~ object?) value)
  (if (yuanxu-module-transformer-contract-valid? transformer field value)
    (yuanxu-module-field-contribution
     target
     (yuanxu-module-field-contract-with-merge
      field
      (yuanxu-module-transformer-contract-merge transformer))
     value)
    (error "Yuanxu module transformer violates its POO contract"
           (yuanxu-module-transformer-contract-diagnostics
            transformer
            field
            value))))
