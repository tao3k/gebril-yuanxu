;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Graph contribution and ordered-application receipt values; payload helpers.

(import (runtime: :clan/poo/object)
)

(import :tao3k/yuanxu/graph/rooted)

(export (import: :tao3k/yuanxu/graph/rooted)
        yuanxu-graph-operation-kind
        yuanxu-graph-contribution-kind
        yuanxu-graph-result-kind
        yuanxu-graph-kind?
        yuanxu-graph-operation-action
        yuanxu-graph-operation-slot
        yuanxu-graph-operation-value
        yuanxu-graph-operation-node
        yuanxu-graph-operation-target
        yuanxu-graph-contribution
        yuanxu-graph-contribution?
        yuanxu-graph-contribution-target
        yuanxu-graph-contribution-operations
        yuanxu-graph-result
        yuanxu-graph-result?
        yuanxu-graph-result-root
        yuanxu-graph-result-changed-passes
        yuanxu-graph-result-applied?
        yuanxu-graph-member?
        yuanxu-graph-value-index
        yuanxu-graph-append-distinct
        yuanxu-graph-append-distinct/indexed
        yuanxu-graph-remove-elements
        yuanxu-graph-list-value
        yuanxu-graph-entry-key
        yuanxu-graph-entry-value
        yuanxu-graph-entry
        yuanxu-graph-alist-set
        yuanxu-graph-alist-ref/default
)


;; : PooGraphOperationKindId
;; | PooGraphOperationKindId = String
(def yuanxu-graph-operation-kind "yuanxu.graph.operation.v1")
;; : PooGraphContributionKindId
;; | PooGraphContributionKindId = String
(def yuanxu-graph-contribution-kind "yuanxu.graph.contribution.v1")
;; : PooGraphResultKindId
;; | PooGraphResultKindId = String
(def yuanxu-graph-result-kind "yuanxu.graph.result.v1")

;;; Kind checks are slot-based so POO extension objects can evolve without
;;; exposing constructor identity to downstream module configs.
(def (yuanxu-graph-kind? value (kind : :string)) => :boolean
  (if (and (object? value) (equal? (.ref value 'kind) kind)) #t #f))

(def (yuanxu-graph-operation-action (operation :~ object?)) (.ref operation 'action))
(def (yuanxu-graph-operation-slot (operation :~ object?)) (.ref operation 'slot))
(def (yuanxu-graph-operation-value (operation :~ object?)) (.ref operation 'value))
(def (yuanxu-graph-operation-node (operation :~ object?)) (.ref operation 'node))
(def (yuanxu-graph-operation-target (operation :~ object?)) (.ref operation 'target))

;;; Contributions keep the target identity outside individual operations so a
;;; profile can patch one node with several ordered edits.
(def (yuanxu-graph-contribution target (operations : :list))
  (let ((target-value target) (operations-value operations))
    (.o kind: yuanxu-graph-contribution-kind
        target: target-value
        operations: operations-value)))

(def (yuanxu-graph-contribution? value) => :boolean
  (yuanxu-graph-kind? value yuanxu-graph-contribution-kind))
(def (yuanxu-graph-contribution-target (contribution :~ yuanxu-graph-contribution?)) (.ref contribution 'target))
(def (yuanxu-graph-contribution-operations (contribution :~ yuanxu-graph-contribution?)) (.ref contribution 'operations))

;;; Ordered application receipt. changed-passes is 0 or 1; applied? records
;;; completion of this pass and makes no fixed-point or convergence claim.
(def (yuanxu-graph-result (root :~ yuanxu-graph?) (changed-passes : :integer) (applied? : :boolean))
  (let ((root-value root) (passes-value changed-passes) (applied-value applied?))
    (.o kind: yuanxu-graph-result-kind
        root: root-value
        changed-passes: passes-value
        applied?: applied-value)))

(def (yuanxu-graph-result? value) => :boolean
  (yuanxu-graph-kind? value yuanxu-graph-result-kind))
(def (yuanxu-graph-result-root (result :~ yuanxu-graph-result?)) (.ref result 'root))
(def (yuanxu-graph-result-changed-passes (result :~ yuanxu-graph-result?)) (.ref result 'changed-passes))
(def (yuanxu-graph-result-applied? (result :~ yuanxu-graph-result?)) (.ref result 'applied?))

(def (yuanxu-graph-member? value (items : :list)) => :boolean
  (if (member value items) #t #f))

;;; Boundary: module extension value index is the policy-visible edge for
;;; module-system behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
(def (yuanxu-graph-value-index (items : :list))
  (let (index (make-hash-table))
    (for-each
     (lambda (value)
       (hash-put! index value #t))
     items)
    index))

;;; Append keeps the base order stable and filters only duplicate extras, which
;;; makes agent-authored list extensions deterministic under repeated demand.
(def (yuanxu-graph-append-distinct (base : :list) (extra : :list))
  (if (null? extra)
    base
    (yuanxu-graph-append-distinct/indexed
     base
     extra
     (yuanxu-graph-value-index base))))

;;; Boundary: module extension append distinct indexed is the policy-visible
;;; edge for module-system behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
(def (yuanxu-graph-append-distinct-added/rev extra seen added-rev)
  (using ((extra : :list) (seen :~ hash-table?) (added-rev : :list))
    (append
   (reverse
    (filter-map
     (lambda (value)
       (and (not (hash-get seen value))
            (begin
              (hash-put! seen value #t)
              value)))
     extra))
   added-rev)))

(def (yuanxu-graph-append-distinct/indexed (base : :list) (extra : :list) (seen :~ hash-table?))
  (let (added
        (yuanxu-graph-append-distinct-added/rev
         extra
         seen
         '()))
    (if (null? added)
      base
      (append base (reverse added)))))

;;; Remove is value-based rather than positional so downstream patches can
;;; delete inherited list elements without knowing the upstream list index.
(def (yuanxu-graph-remove-elements/rev items removed-index kept-rev)
  (using ((items :- :list) (removed-index :~ hash-table?) (kept-rev :- :list))
    (cond
   ((null? items) kept-rev)
   ((hash-get removed-index (car items))
    (yuanxu-graph-remove-elements/rev
     (cdr items)
     removed-index
     kept-rev))
   (else
    (yuanxu-graph-remove-elements/rev
     (cdr items)
     removed-index
     (cons (car items) kept-rev))))))

(def (yuanxu-graph-remove-elements (items : :list) (removed : :list))
  (if (null? removed)
    items
    (let (removed-index (yuanxu-graph-value-index removed))
      (filter (lambda (value)
                (not (hash-get removed-index value)))
              items))))

;;; Boundary: module extension list value is the policy-visible edge for
;;; module-system behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
;; : (-> PooModuleSlotValue [PooModuleSlotValue])
(def (yuanxu-graph-list-value value)
  (cond ((null? value) '())
        ((list? value) value)
        (else (list value))))

(def (yuanxu-graph-entry-key (entry : :pair))
  (car entry))

(def (yuanxu-graph-entry-value (entry : :pair))
  (cdr entry))

;; : (-> Symbol PooModuleSlotValue PooModuleSlotEntry)
(def (yuanxu-graph-entry key value)
  (cons key value))

;;; Boundary: module extension alist set is the policy-visible edge for module-
;;; system behavior, keeping validation, lookup, or projection responsibilities
;;; centralized for callers.
(def (yuanxu-graph-alist-set (entries : :list) key value)
  (let loop ((entries entries))
    (cond ((null? entries)
           (list (yuanxu-graph-entry key value)))
          ((equal? (yuanxu-graph-entry-key (car entries)) key)
           (cons (yuanxu-graph-entry key value)
                 (cdr entries)))
          (else (cons (car entries)
                      (loop (cdr entries)))))))

;;; Boundary: module extension alist ref default is the policy-visible edge for
;;; module-system behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
(def (yuanxu-graph-alist-ref/default (entries : :list) key default-value)
  (let (entry (assoc key entries))
    (if entry (cdr entry) default-value)))

;; yuanxu-graph-slots-merge
;;   : (-> PooModuleSlotMap PooModuleSlotMap PooModuleSlotMap)
;;   | doc m%
;;       `yuanxu-graph-slots-merge base extra` overlays slot
;;       values from `extra` while preserving the first-seen slot order from
;;       `base`; new slot keys are appended in first override order.
;;
;;       # Examples
;;       ```scheme
;;       (yuanxu-graph-slots-merge
;;        '((mode . dev) (features . (base)))
;;        '((mode . prod) (extra . #t)))
;;       ;; => ((mode . prod) (features base) (extra . #t))
;;       ```
;;     %
