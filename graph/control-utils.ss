;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: pure helpers for graph control proof projections.
;;; Invariant: no runtime execution; helpers only shape graph facts.

(import (only-in :std/list/list any every filter fold)
        :tao3k/yuanxu/graph/types-core
        :tao3k/yuanxu/graph/algorithms)

(export +yuanxu-graph-conditional-edge-kinds+
        +yuanxu-graph-loop-edge-kinds+
        control-row
        control-row-if
        graph-entry-ids
        graph-finish-ids
        graph-dead-end-ids
        control-finish-total?
        control-diagnostic-rows
        graph-metadata-ref/default
        metadata-ref/default
        edge-pairs-by-kinds
        edge-targets-by-kinds
        undeclared-edge-pairs/rev
        remove-ids
        intersection-ids
        ids-subset?)

;; : [Symbol]
(def +yuanxu-graph-conditional-edge-kinds+
  '(conditional branch router))

;; : [Symbol]
(def +yuanxu-graph-loop-edge-kinds+
  '(loop back-edge retry self-loop))

(def (control-row (key : :symbol) value)
  (cons key value))

(def (control-row-if condition (key : :symbol) value (rows : :list))
  (if condition
    (cons (cons key value) rows)
    rows))

(def (graph-entry-ids (graph-value :~ yuanxu-graph?) root-ids)
  (let ((explicit-ids (graph-metadata-ref/default graph-value
                                                  'entry-ids
                                                  #f)))
    (if explicit-ids
      explicit-ids
      (let ((explicit-id (graph-metadata-ref/default graph-value
                                                     'entry-id
                                                     #f)))
        (if explicit-id
          (list explicit-id)
          root-ids)))))

(def (graph-finish-ids (graph-value :~ yuanxu-graph?) terminal-ids)
  (let ((explicit-ids (graph-metadata-ref/default graph-value
                                                  'finish-ids
                                                  #f)))
    (if explicit-ids
      explicit-ids
      (let ((explicit-id (graph-metadata-ref/default graph-value
                                                     'finish-id
                                                     #f)))
        (if explicit-id
          (list explicit-id)
          terminal-ids)))))

(def (graph-dead-end-ids (graph-value :~ yuanxu-graph?) (reachable-ids : :list) (finish-ids : :list))
  (let ((finish-index (ids->membership-index finish-ids))
        (outgoing-node-index
         (edge-source-index (yuanxu-graph-edges graph-value))))
    (select-ids
     (lambda (id)
       (and (not (hash-key? finish-index id))
            (not (hash-key? outgoing-node-index id))))
     reachable-ids)))

(def (control-finish-total? (node-ids : :list)
                            (entry-ids : :list)
                            (finish-ids : :list)
                            (reachable-ids : :list)
                            (finish-reachable-ids : :list)
                            (undeclared-edge-pairs : :list)
                            (dead-end-ids : :list)) => :boolean
  (if (and (not (null? entry-ids))
           (not (null? finish-ids))
           (ids-subset? entry-ids node-ids)
           (ids-subset? finish-ids node-ids)
           (null? undeclared-edge-pairs)
           (null? dead-end-ids)
           (ids-subset? reachable-ids finish-reachable-ids))
    #t #f))

(def (control-diagnostic-rows (node-ids : :list)
                              (entry-ids : :list)
                              (finish-ids : :list)
                              (undeclared-edge-pairs : :list)
                              (branch-target-ids : :list)
                              (unreachable-ids : :list)
                              (dead-end-ids : :list)
                              (finish-unreachable-ids : :list)
                              unexpected-cycle-path)
  (reverse
   (let* ((rows '())
          (rows (control-row-if (null? entry-ids)
                                'missing-entry #t rows))
          (rows (control-row-if (null? finish-ids)
                                'missing-finish #t rows))
          (rows (control-row-if (not (ids-subset? entry-ids node-ids))
                                'undeclared-entry-ids
                                (remove-ids node-ids entry-ids)
                                rows))
          (rows (control-row-if (not (ids-subset? finish-ids node-ids))
                                'undeclared-finish-ids
                                (remove-ids node-ids finish-ids)
                                rows))
          (rows (control-row-if (not (null? undeclared-edge-pairs))
                                'undeclared-edge-pairs
                                undeclared-edge-pairs
                                rows))
          (rows (control-row-if (not (ids-subset? branch-target-ids node-ids))
                                'undeclared-branch-targets
                                (remove-ids node-ids branch-target-ids)
                                rows))
          (rows (control-row-if (not (null? unreachable-ids))
                                'unreachable-ids
                                unreachable-ids
                                rows))
          (rows (control-row-if (not (null? dead-end-ids))
                                'dead-end-ids
                                dead-end-ids
                                rows))
          (rows (control-row-if (not (null? finish-unreachable-ids))
                                'finish-unreachable-ids
                                finish-unreachable-ids
                                rows))
          (rows (control-row-if unexpected-cycle-path
                                'unexpected-cycle-path
                                unexpected-cycle-path
                                rows)))
     rows)))

(def (graph-metadata-ref/default (graph-value :~ yuanxu-graph?) (key : :symbol) default)
  (metadata-ref/default key
                        (yuanxu-graph-metadata graph-value)
                        default))

(def (metadata-ref/default (key : :symbol) (metadata : :list) default)
  (let (entry (assoc key metadata))
    (if entry
      (cdr entry)
      default)))

(def (edge-pairs-by-kinds (graph-value :~ yuanxu-graph?) (edge-kinds : :list))
  (reverse
   (edge-pairs-by-kinds/rev (yuanxu-graph-edges graph-value)
                            edge-kinds
                            '())))

(def (edge-pairs-by-kinds/rev edges edge-kinds pairs-rev)
  (using ((edges : :list) (edge-kinds : :list) (pairs-rev : :list))
    (fold
   (lambda (edge pairs)
     (if (symbol-member? (yuanxu-graph-edge-kind edge) edge-kinds)
       (cons (list (yuanxu-graph-edge-from edge)
                   (yuanxu-graph-edge-to edge))
             pairs)
       pairs))
   pairs-rev
   edges)))

(def (edge-targets-by-kinds (graph-value :~ yuanxu-graph?) (edge-kinds : :list))
  (reverse
   (edge-targets-by-kinds/rev (yuanxu-graph-edges graph-value)
                              edge-kinds
                              '())))

(def (edge-targets-by-kinds/rev edges edge-kinds ids-rev)
  (using ((edges : :list) (edge-kinds : :list) (ids-rev : :list))
    (fold
   (lambda (edge ids)
     (if (symbol-member? (yuanxu-graph-edge-kind edge) edge-kinds)
       (cons (yuanxu-graph-edge-to edge) ids)
       ids))
   ids-rev
   edges)))

(def (undeclared-edge-pairs/rev (edges : :list) (node-ids : :list) (pairs-rev : :list))
  (undeclared-edge-pairs/indexed/rev
   edges (ids->membership-index node-ids) pairs-rev))

(def (undeclared-edge-pairs/indexed/rev edges node-index pairs-rev)
  (using ((edges : :list) (node-index :~ hash-table?) (pairs-rev : :list))
    (fold
   (lambda (edge pairs)
     (if (and (hash-key? node-index (yuanxu-graph-edge-from edge))
              (hash-key? node-index (yuanxu-graph-edge-to edge)))
       pairs
       (cons (list (yuanxu-graph-edge-from edge)
                   (yuanxu-graph-edge-to edge))
             pairs)))
   pairs-rev
   edges)))

(def (select-ids predicate ids)
  (using ((predicate : :procedure) (ids : :list))
    (filter predicate ids)))

(def (remove-ids (ids-to-remove : :list) (ids : :list))
  (let (remove-index (ids->membership-index ids-to-remove))
    (filter
     (lambda (id) (not (hash-key? remove-index id)))
     ids)))

(def (intersection-ids (ids : :list) (candidates : :list))
  (let (candidate-index (ids->membership-index candidates))
    (filter
     (lambda (id) (hash-key? candidate-index id))
     ids)))

(def (ids-subset? (subset : :list) (ids : :list)) => :boolean
  (let (id-index (ids->membership-index ids))
    (if (every (lambda (id) (hash-key? id-index id)) subset) #t #f)))

(def (ids->membership-index ids)
  (using (ids : :list)
    (let (index (make-hash-table))
    (for-each (lambda (id) (hash-put! index id #t)) ids)
    index)))

(def (edge-source-index edges)
  (using (edges : :list)
    (let (index (make-hash-table))
    (for-each
     (lambda (edge)
       (hash-put! index (yuanxu-graph-edge-from edge) #t))
     edges)
    index)))

(def (id-member? id ids)
  (using (ids : :list)
    (if (any (lambda (candidate) (equal? id candidate)) ids) #t #f)))

(def (symbol-member? id ids)
  (using ((id : :symbol) (ids : :list))
    (if (any (lambda (candidate) (eq? id candidate)) ids) #t #f)))
