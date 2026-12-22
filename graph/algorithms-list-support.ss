;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: pure graph algorithms over composed POO graph facts.
;;; Invariant: algorithms emit analysis facts only; runtime execution is out.

(import :tao3k/yuanxu/graph/types-core
        (only-in :std/list/list group-same)
        (only-in :std/struct/queue dequeue! enqueue! make-Queue queue-empty?))

(export yuanxu-graph-node-ids/rev
        yuanxu-graph-node-ids
        yuanxu-graph-edge-pairs/rev
        yuanxu-graph-edge-pairs
        ;; Internal traversal primitives shared by algorithms and rooted views.
        graph-adjacency-ref
        edge-pairs->outgoing-index
        edge-pairs->incoming-index
        walk-adjacency/indexed)

(def (yuanxu-graph-node-ids/rev (nodes : :list) (ids-rev : :list))
  (let loop ((nodes nodes) (ids-rev ids-rev))
    (if (null? nodes)
      ids-rev
      (loop (cdr nodes)
            (cons (yuanxu-graph-node-id (car nodes)) ids-rev)))))

(def (yuanxu-graph-node-ids (graph-value :~ yuanxu-graph?))
  (reverse
   (yuanxu-graph-node-ids/rev
    (yuanxu-graph-nodes graph-value)
    '())))

(def (yuanxu-graph-edge-pairs/rev (edges : :list) (pairs-rev : :list))
  (let loop ((edges edges) (pairs-rev pairs-rev))
    (if (null? edges)
      pairs-rev
      (loop (cdr edges)
            (cons (list (yuanxu-graph-edge-from (car edges))
                        (yuanxu-graph-edge-to (car edges)))
                  pairs-rev)))))

(def (yuanxu-graph-edge-pairs (graph-value :~ yuanxu-graph?))
  (reverse
   (yuanxu-graph-edge-pairs/rev
    (yuanxu-graph-edges graph-value)
    '())))

;; A caller prepares one adjacency index for all views of the same graph.
(def (graph-adjacency-ref (index :~ hash-table?) id)
  (or (hash-get index id) '()))

;; Structural POO graphs collapse repeated edges. Workflow views expose
;; the original edge order and multiplicity, so group the authored rows.
(def (edge-pairs->adjacency-index edge-pairs endpoint neighbor)
  (using ((edge-pairs : :list) (endpoint : :procedure) (neighbor : :procedure))
    (def rows (make-hash-table))
  (for-each
    (lambda (bucket)
      (hash-put! rows (endpoint (car bucket)) (map neighbor bucket)))
    (group-same edge-pairs key: endpoint))
  rows))

(def (edge-pairs->outgoing-index (edge-pairs : :list))
  (edge-pairs->adjacency-index edge-pairs car cadr))

(def (edge-pairs->incoming-index (edge-pairs : :list))
  (edge-pairs->adjacency-index edge-pairs cadr car))

(def (walk-adjacency/indexed (adjacency-index :~ hash-table?) (start-ids : :list))
  (let ((visited (make-hash-table))
        (pending (make-Queue)))
    (for-each (lambda (id) (enqueue! pending id)) start-ids)
    (let loop ((result-rev '()))
      (if (queue-empty? pending)
        (reverse result-rev)
        (let (id (dequeue! pending))
          (if (hash-key? visited id)
            (loop result-rev)
            (begin
              (hash-put! visited id #t)
              (for-each
               (lambda (neighbor) (enqueue! pending neighbor))
               (graph-adjacency-ref adjacency-index id))
              (loop (cons id result-rev)))))))))
