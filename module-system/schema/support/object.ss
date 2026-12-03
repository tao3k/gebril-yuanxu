;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: module object schema, slot defaults, and object catalog merge.

(import (runtime: :gerbil/core)
        (runtime: :clan/poo/object)
        :tao3k/yuanxu/graph/interface
        :tao3k/yuanxu/module-system/schema/support/contracts
        :tao3k/yuanxu/module-system/schema/support/field-resolution)

(import :tao3k/yuanxu/module-system/schema/support/object-slots)

(export yuanxu-module-object
        yuanxu-module-object?
        yuanxu-module-object-identity
        yuanxu-module-object-inherits
        yuanxu-module-object-fields
        yuanxu-module-object-metadata
        yuanxu-module-object-inheritance-chain-cache
        yuanxu-module-object-validation-cache
        yuanxu-module-object-constant-slot
        yuanxu-module-object-fields-slot
        yuanxu-module-object-constant-slot-ref
        yuanxu-module-object-constant-slot-ref/default
        yuanxu-module-object-field-identity
        yuanxu-module-object-field-index
        yuanxu-module-object-identity-hash-ref
        yuanxu-module-object-field-set
        yuanxu-module-object-fields-merge
        yuanxu-module-object-inherited-fields
        yuanxu-module-object-resolved-fields
        yuanxu-module-object-resolved-field-index
        yuanxu-module-object-field/index
        yuanxu-module-object-field/in-fields
        yuanxu-module-object-field
        yuanxu-module-object-default-slots
        yuanxu-module-object-alist-set
        yuanxu-module-object-slots-merge
        yuanxu-module-object-node/default-slots
        yuanxu-module-object-node
        yuanxu-module-object-contribution
        yuanxu-module-object-contribution/index
        yuanxu-module-object-contributions
        yuanxu-module-objects-node
        yuanxu-module-objects-index
        yuanxu-module-objects-ref/index
        yuanxu-module-objects-ref
        yuanxu-module-objects-contributions-by-target
        yuanxu-module-objects-fast-extension-child-state
        yuanxu-module-objects-fast-extension-result
        yuanxu-module-objects-resolve-contributions/node
        yuanxu-module-objects-resolve-contributions)

;;; Module objects are POO-side schemas. They can inherit fields, but they do
;;; not instantiate modules or evaluate user config.
(def (yuanxu-module-object (identity : :symbol) (inherits : :list) (fields : :list) metadata)
  (let ((identity-value identity)
        (inherits-value inherits)
        (fields-value fields)
        (metadata-value metadata))
    (make-object
     ;; POO owns precedence and cycle rejection.  `inherits` is retained
     ;; as domain metadata, but it is also the actual prototype parent list.
     supers: inherits-value
     defaults: '((fields . ()))
     slots: (list
             (yuanxu-module-object-constant-slot
              'kind
              yuanxu-module-object-kind)
             (yuanxu-module-object-constant-slot
              'identity
              identity-value)
             (yuanxu-module-object-constant-slot
              'inherits
              inherits-value)
             (yuanxu-module-object-constant-slot
              'direct-fields
              fields-value)
             (yuanxu-module-object-fields-slot fields-value)
             (yuanxu-module-object-constant-slot
              'metadata
              metadata-value)
             (yuanxu-module-object-constant-slot
              'inheritance-chain-cache
              (vector #f '()))
             (yuanxu-module-object-constant-slot
              'validation-cache
              (vector #f #f))))))

(def (yuanxu-module-object? value) => :boolean
  (if (and (object? value)
           (let (kind (yuanxu-module-object-constant-slot-ref/default
                       value
                       'kind
                       +yuanxu-module-object-slot-missing+))
             (if (eq? kind +yuanxu-module-object-slot-missing+)
               (yuanxu-module-object-kind? value yuanxu-module-object-kind)
               (equal? kind yuanxu-module-object-kind))))
    #t #f))

(def (yuanxu-module-object-identity (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'identity))
(def (yuanxu-module-object-inherits (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'inherits))
(def (yuanxu-module-object-fields (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'direct-fields))
(def (yuanxu-module-object-metadata (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'metadata))

(def (yuanxu-module-object-inheritance-chain-cache (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'inheritance-chain-cache))

(def (yuanxu-module-object-validation-cache (object :~ object?))
  (yuanxu-module-object-constant-slot-ref object 'validation-cache))

;;; Field slots are computed from the superclass chain, letting child objects
;;; override or add fields without duplicating inherited object metadata.
(def (yuanxu-module-object-fields-slot (fields : :list))
  (cons 'fields
        ($computed-slot-spec
         (lambda (_self superfun)
           (yuanxu-module-object-fields-merge
            (superfun)
            fields)))))

;; yuanxu-module-object-fields-merge
;;   | doc m%
;;       `yuanxu-module-object-fields-merge` folds extra contracts through
;;       field identity replacement so inheritance and explicit field override
;;       use the same ordering rule.
;;
;;       # Examples
;;       ```scheme
;;       (yuanxu-module-object-fields-merge base-fields extra-fields)
;;       ;; => merged-fields
;;       ```
;;     %
(def (yuanxu-module-object-fields-merge (base : :list) (extra : :list))
  (let ((base-seen (make-hash-table))
        (override-seen (make-hash-table))
        (overrides (make-hash-table))
        (new-seen (make-hash-table))
        (replacement-used (make-hash-table)))
    (for-each
     (lambda (field)
       (hash-put! base-seen
                  (yuanxu-module-object-field-identity field)
                  #t))
     base)
    (def (finish-field field)
      (let (identity
            (yuanxu-module-object-field-identity field))
        (if (and (yuanxu-module-object-identity-hash-ref
                  override-seen
                  identity)
                 (not (yuanxu-module-object-identity-hash-ref
                       replacement-used
                       identity)))
          (begin
            (hash-put! replacement-used identity #t)
            (yuanxu-module-object-identity-hash-ref
             overrides
             identity))
          field)))
    (def (finish-base/rev fields fields-rev)
      (using ((fields : :list) (fields-rev : :list))
        (if (null? fields)
        fields-rev
        (finish-base/rev (cdr fields)
                         (cons (finish-field (car fields)) fields-rev)))))
    (def (finish-new/rev identities fields-rev)
      (using ((identities : :list) (fields-rev : :list))
        (if (null? identities)
        fields-rev
        (finish-new/rev
         (cdr identities)
         (cons (yuanxu-module-object-identity-hash-ref
                overrides
                (car identities))
               fields-rev)))))
    (def (finish new-identities)
      (using (new-identities : :list)
        (reverse
       (finish-new/rev
        (reverse new-identities)
        (finish-base/rev base '())))))
    (let loop ((fields extra) (new-identities '()))
      (if (null? fields)
        (finish new-identities)
        (let* ((field (car fields))
               (identity
                (yuanxu-module-object-field-identity field))
               (next-new-identities
                (if (or (yuanxu-module-object-identity-hash-ref
                         base-seen
                         identity)
                        (yuanxu-module-object-identity-hash-ref
                         new-seen
                         identity))
                  new-identities
                  (begin
                    (hash-put! new-seen identity #t)
                    (cons identity new-identities)))))
          (hash-put! override-seen identity #t)
          (hash-put! overrides identity field)
          (loop (cdr fields) next-new-identities))))))

;;; Inherited field resolution builds a zero-field POO child.  Parent
;;; precedence, duplicate ancestry, and inconsistent graphs therefore remain
;;; owned by gerbil-poo rather than a second local traversal.
(def (yuanxu-module-object-inherited-fields (inherits : :list))
  (if (null? inherits)
    '()
    (.ref
     (make-object
      supers: inherits
      defaults: '((fields . ()))
      slots: (list (yuanxu-module-object-fields-slot '())))
     'fields)))

;;; Field demand always follows the runtime lazy slot chain.  Leaf objects hit
;;; the same protocol with the empty `fields` default as their recursion base.
(def (yuanxu-module-object-resolved-fields (object :~ object?))
  (.ref object 'fields))

(def (yuanxu-module-object-resolved-field-index (object :~ object?))
  (yuanxu-module-object-field-index
   (yuanxu-module-object-resolved-fields object)))

(def (yuanxu-module-object-field/index (field-index :~ hash-table?) identity)
  (yuanxu-module-object-identity-hash-ref field-index identity))

;;; Linear field lookup is retained for one-off access; repeated contribution
;;; mapping should use the indexed lookup path.
(def (yuanxu-module-object-field/in-fields (fields : :list) identity)
  (find (lambda (field)
          (equal? (yuanxu-module-object-field-identity field)
                  identity))
        fields))

;; yuanxu-module-object-field
;;   | contract: resolves inherited fields before selecting by identity
;;   | doc m%
;;       # Examples
;;
;;       ```scheme
;;       (yuanxu-module-object-field object 'backend)
;;       ;; => field contract or #f
;;       ```
;;     %
(def (yuanxu-module-object-field (object :~ object?) identity)
  (yuanxu-module-object-field/in-fields
   (yuanxu-module-object-resolved-fields object)
   identity))

;;; Default slot materialization is a pure projection from field contracts;
;;; override rows merge only after every identity has its contract-owned value.
(def (yuanxu-module-object-default-slots (object :~ object?))
  (map (lambda (field)
         (cons (yuanxu-module-field-contract-identity field)
               (yuanxu-module-field-contract-default field)))
       (yuanxu-module-object-resolved-fields object)))

;;; Slot alist replacement preserves the first key position and updates only
;;; the matching row, matching extension slot merge order.
(def (yuanxu-module-object-alist-set (entries : :list) key value)
  (cond ((null? entries) (list (cons key value)))
        ((equal? (caar entries) key) (cons (cons key value) (cdr entries)))
        (else (cons (car entries)
                    (yuanxu-module-object-alist-set
                     (cdr entries)
                     key
                     value)))))

;; yuanxu-module-object-slots-merge
;;   | doc m%
;;       `yuanxu-module-object-slots-merge` folds object rows through the
;;       alist setter, preserving first declaration order while allowing later
;;       rows to override by key.
;;
;;       # Examples
;;       ```scheme
;;       (yuanxu-module-object-slots-merge base-slots extra-slots)
;;       ;; => merged-slots
;;       ```
;;     %
(def (yuanxu-module-object-slots-merge (base : :list) (extra : :list))
  (let ((base-seen (make-hash-table))
        (override-seen (make-hash-table))
        (overrides (make-hash-table))
        (new-seen (make-hash-table))
        (replacement-used (make-hash-table)))
    (for-each
     (lambda (entry)
       (hash-put! base-seen (car entry) #t))
     base)
    (def (finish-entry entry)
      (using (entry : :pair)
        (let (key (car entry))
        (if (and (yuanxu-module-config-slot-key-hash-ref
                  override-seen
                  key)
                 (not (yuanxu-module-config-slot-key-hash-ref
                       replacement-used
                       key)))
          (begin
            (hash-put! replacement-used key #t)
            (cons key
                  (yuanxu-module-config-slot-key-hash-ref
                   overrides
                   key)))
          entry))))
    (def (finish-base/rev entries rows-rev)
      (using ((entries : :list) (rows-rev : :list))
        (if (null? entries)
        rows-rev
        (finish-base/rev (cdr entries)
                         (cons (finish-entry (car entries)) rows-rev)))))
    (def (finish-new/rev keys rows-rev)
      (using ((keys : :list) (rows-rev : :list))
        (if (null? keys)
        rows-rev
        (finish-new/rev
         (cdr keys)
         (cons (cons (car keys)
                     (yuanxu-module-config-slot-key-hash-ref
                      overrides
                      (car keys)))
               rows-rev)))))
    (def (finish new-keys)
      (using (new-keys : :list)
        (reverse
       (finish-new/rev
        (reverse new-keys)
        (finish-base/rev base '())))))
    (let loop ((entries extra) (new-keys '()))
      (if (null? entries)
        (finish new-keys)
        (let* ((entry (car entries))
               (key (car entry))
               (next-new-keys
                (if (or (yuanxu-module-config-slot-key-hash-ref
                         base-seen
                         key)
                        (yuanxu-module-config-slot-key-hash-ref
                         new-seen
                         key))
                  new-keys
                  (begin
                    (hash-put! new-seen key #t)
                    (cons key new-keys)))))
          (hash-put! override-seen key #t)
          (hash-put! overrides key (cdr entry))
          (loop (cdr entries) next-new-keys))))))

;;; Object nodes are extension nodes seeded with field defaults; downstream
;;; contributions only need to provide changed slots.
(def (yuanxu-module-object-node/default-slots (object :~ object?) (default-slots : :list) (slots : :list) (children : :list))
  (yuanxu-graph-rooted
   (yuanxu-module-object-identity object)
   (yuanxu-module-object-slots-merge
    default-slots
    slots)
   children))

(def (yuanxu-module-object-node (object :~ object?) (slots : :list) (children : :list))
  (yuanxu-module-object-node/default-slots
   object
   (yuanxu-module-object-default-slots object)
   slots
   children))

;;; Object contribution converts one user slot row into a typed field
;;; contribution and fails loudly when the object schema has no such field.
(def (yuanxu-module-object-contribution (object :~ object?) (entry : :pair))
  (let (field (yuanxu-module-object-field object (car entry)))
    (if field
      (yuanxu-module-field-contribution
       (yuanxu-module-object-identity object)
       field
       (cdr entry))
      (error "unknown Yuanxu module object field"
             (yuanxu-module-object-identity object)
             (car entry)))))

;;; Indexed contribution conversion keeps large object updates from rescanning
;;; resolved fields for every user-provided row.
(def (yuanxu-module-object-contribution/index (object :~ object?) (field-index :~ hash-table?) (entry : :pair))
  (let (field (hash-get field-index (car entry)))
    (if field
      (yuanxu-module-field-contribution
       (yuanxu-module-object-identity object)
       field
       (cdr entry))
      (error "unknown Yuanxu module object field"
             (yuanxu-module-object-identity object)
             (car entry)))))

;;; Object contribution mapping preserves one indexed field-contract lookup per
;;; user row, keeping unknown fields as failures instead of silent slots.
(def (yuanxu-module-object-contributions (object :~ object?) (entries : :list))
  (let (field-index
        (yuanxu-module-object-resolved-field-index object))
    (map (lambda (entry)
           (yuanxu-module-object-contribution/index
            object
            field-index
            entry))
         entries)))

;;; The object namespace is a regular extension graph root; object schemas
;;; project independently into child nodes before runtime contributions merge.
(def (yuanxu-module-object-nodes objects)
  (using (objects : :list)
    (map (lambda (object)
         (yuanxu-module-object-node object '() '()))
       objects)))

(def (yuanxu-module-objects-node (objects : :list))
  (yuanxu-graph-rooted
   yuanxu-module-objects-root-identity
   '((namespace . objects))
   (yuanxu-module-object-nodes objects)))

;;; Object indexes materialize the catalog identity boundary once so inherit and
;;; merge callers can resolve child nodes without repeated child scans.
(def (yuanxu-module-objects-index (objects-node :~ object?))
  (let (index (make-hash-table))
    (for-each
     (lambda (child)
       (hash-put! index
                  (yuanxu-graph-root-id child)
                  child))
     (yuanxu-graph-root-children objects-node))
    index))

(def (yuanxu-module-objects-ref/index (objects-index :~ hash-table?) identity)
  (yuanxu-module-object-identity-hash-ref objects-index identity))

(def (yuanxu-module-objects-ref (objects-node :~ object?) identity)
  (yuanxu-graph-root-ref
   (yuanxu-graph-root-children objects-node)
   identity))

;; yuanxu-module-objects-contributions-by-target
;;   | doc m%
;;       `yuanxu-module-objects-contributions-by-target` groups field
;;       contributions by target identity so extension children can be updated
;;       without repeatedly scanning the full contribution list.
;;
;;       # Examples
;;       ```scheme
;;       (yuanxu-module-objects-contributions-by-target contributions)
;;       ;; => target-contribution-table
;;       ```
;;     %
(def (yuanxu-module-objects-contributions-by-target (contributions : :list))
  (let (groups (make-hash-table))
    (let loop ((remaining contributions))
      (if (null? remaining)
        groups
        (let* ((contribution (car remaining))
               (target
                (yuanxu-module-field-contribution-target contribution))
               (group (hash-get groups target)))
          (hash-put! groups
                     target
                     (if group
                       (cons contribution group)
                       (list contribution)))
          (loop (cdr remaining)))))))

;;; Fast child state updates only children that have grouped contributions while
;;; preserving untouched child nodes and tracking whether any merge changed.
(def (yuanxu-module-objects-fast-extension-child-state (groups :~ hash-table?) state (child :~ object?))
  (and state
       (let* ((next-children (car state))
              (changed? (cdr state))
              (target (yuanxu-graph-root-id child))
              (target-contributions (hash-get groups target)))
         (if target-contributions
           (let (child-result
                 (yuanxu-module-config-fast-extension-result
                  child
                  (reverse target-contributions)))
             (and child-result
                  (let ((next-child
                         (yuanxu-graph-result-root child-result))
                        (child-changed?
                         (> (yuanxu-graph-result-changed-passes
                             child-result)
                            0)))
                    (cons (cons next-child next-children)
                          (or changed? child-changed?)))))
          (cons (cons child next-children) changed?)))))

(def (yuanxu-module-objects-fast-extension-child-state/fold groups children state)
  (using ((groups :~ hash-table?) (children : :list))
    (if (null? children)
    state
    (yuanxu-module-objects-fast-extension-child-state/fold
     groups
     (cdr children)
     (yuanxu-module-objects-fast-extension-child-state
      groups
      state
      (car children))))))

;;; Fast extension result is valid only for contributions to direct children.
;;; A root-targeted operation must run through the extension graph so it can
;;; update root slots (or extend/remove children) before child contributions.
(def (yuanxu-module-objects-fast-extension-result (objects-node :~ object?) (contributions : :list))
  (and (equal? (yuanxu-graph-root-id objects-node)
               yuanxu-module-objects-root-identity)
       (let* ((groups
               (yuanxu-module-objects-contributions-by-target contributions))
              (slots
               (yuanxu-graph-root-payload objects-node))
              (state
               (yuanxu-module-objects-fast-extension-child-state/fold
                groups
                (yuanxu-graph-root-children objects-node)
                (cons '() #f))))
         (and (not (hash-get groups yuanxu-module-objects-root-identity))
              state
              (yuanxu-graph-result
               (yuanxu-graph-rooted
                yuanxu-module-objects-root-identity
                slots
                (reverse (car state)))
               (if (cdr state) 1 0)
               #t)))))

;;; Object contribution resolution prefers the objects-root fast path and
;;; delegates to the generic extension graph outside that proven boundary.
(def (yuanxu-module-objects-resolve-contributions/node
      (objects-node :~ object?) (contributions : :list))
  (let (fast-result
        (yuanxu-module-objects-fast-extension-result objects-node
                                                       contributions))
    (if fast-result
      (yuanxu-module-field-resolution-result fast-result contributions)
      (yuanxu-module-field-contributions-resolve
       objects-node contributions))))

(def (yuanxu-module-objects-resolve-contributions (objects : :list) (contributions : :list))
  (yuanxu-module-objects-resolve-contributions/node
   (yuanxu-module-objects-node objects)
   contributions))
