;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Rooted containment views use the ordinary Graph nodes and edges. Node IDs
;;; are paths, so equal local names in different branches remain distinct.
;;; Payloads belong to callers. All reachability uses the shared graph walker.
(import (only-in :std/list/list find last)
        (runtime: :clan/poo/object)
        :tao3k/yuanxu/graph/types
        (only-in :tao3k/yuanxu/graph/types-core yuanxu-graph/checked)
        :tao3k/yuanxu/graph/algorithms
        (only-in :tao3k/yuanxu/graph/algorithms-list-support
                 graph-adjacency-ref edge-pairs->outgoing-index walk-adjacency/indexed))
(export (import: :tao3k/yuanxu/graph/types)
        yuanxu-graph-rooted
        yuanxu-graph-root-id
        yuanxu-graph-root-payload
        yuanxu-graph-root-children
        yuanxu-graph-root-ref
        yuanxu-graph-root-replace
        yuanxu-graph-root-replace-payload
        yuanxu-graph-root-transform
        yuanxu-graph-root-snapshot)

(def (yuanxu-graph-root-id (value :~ yuanxu-graph?))
  (last (yuanxu-graph-id value)))

(def (graph-root-node value)
  (using (value :~ yuanxu-graph?)
    (find (lambda (node)
          (equal? (yuanxu-graph-node-id node) (yuanxu-graph-id value)))
        (yuanxu-graph-nodes value))))

(def (yuanxu-graph-root-payload (value :~ yuanxu-graph?))
  (yuanxu-graph-node-payload (graph-root-node value)))

(def (graph-path-rebase path old-root new-root)
  (using ((path : :list) (old-root : :list) (new-root : :list))
    (append new-root (list-tail path (length old-root)))))

(def (graph-path-has-prefix? path prefix)
  (using ((path : :list) (prefix : :list))
    (if (let loop ((p path) (pre prefix))
        (cond
         ((null? pre) #t)
         ((null? p) #f)
         ((equal? (car p) (car pre)) (loop (cdr p) (cdr pre)))
         (else #f)))
    #t #f)))

(def (graph-facts-canonical? nodes edges root)
  (using ((nodes : :list) (edges : :list) (root : :list))
    (if (and (andmap (lambda (n) (graph-path-has-prefix? (yuanxu-graph-node-id n) root)) nodes)
           (andmap (lambda (e)
                     (and (graph-path-has-prefix? (yuanxu-graph-edge-from e) root)
                          (graph-path-has-prefix? (yuanxu-graph-edge-to e) root)))
                   edges))
    #t #f)))

(def (graph-root-rebase value new-root)
  (using ((value :~ yuanxu-graph?) (new-root : :list))
    (let* ((old-root (yuanxu-graph-id value))
         (nodes (yuanxu-graph-nodes value))
         (edges (yuanxu-graph-edges value)))
    (if (and (equal? old-root new-root)
             (graph-facts-canonical? nodes edges new-root))
      value
      (let ((old-len (length old-root)))
        (def (rebase path)
          (append new-root (list-tail path old-len)))
        (yuanxu-graph
         new-root
         (map (lambda (node)
                (yuanxu-graph-node
                 (rebase (yuanxu-graph-node-id node))
                 (yuanxu-graph-node-payload node)
                 (yuanxu-graph-node-metadata node)))
              nodes)
         (map (lambda (edge)
                (yuanxu-graph-edge
                 (rebase (yuanxu-graph-edge-from edge))
                 (rebase (yuanxu-graph-edge-to edge))
                 (yuanxu-graph-edge-kind edge)
                 (yuanxu-graph-edge-metadata edge)))
              edges)
         (yuanxu-graph-metadata value)))))))

;; Append a child's rebased nodes and edges directly into accumulators without
;; materializing a throwaway intermediate `yuanxu-graph` POO object.
(def (graph-append-rebased-child! child new-root root nodes-rev edges-rev)
  (using ((child :~ yuanxu-graph?) (new-root : :list) (root : :list) (nodes-rev : :list) (edges-rev : :list))
    (let* ((old-root (yuanxu-graph-id child))
         (c-nodes (yuanxu-graph-nodes child))
         (c-edges (yuanxu-graph-edges child))
         (with-contain (cons (yuanxu-graph-edge root new-root 'contains) edges-rev)))
    (if (and (equal? old-root new-root)
             (graph-facts-canonical? c-nodes c-edges new-root))
      (values (foldl cons nodes-rev c-nodes)
              (foldl cons with-contain c-edges))
      (let ((old-len (length old-root)))
        (def (rebase path)
          (append new-root (list-tail path old-len)))
        (values
         (foldl (lambda (n acc)
                  (cons (yuanxu-graph-node
                         (rebase (yuanxu-graph-node-id n))
                         (yuanxu-graph-node-payload n)
                         (yuanxu-graph-node-metadata n))
                        acc))
                nodes-rev c-nodes)
         (foldl (lambda (e acc)
                  (cons (yuanxu-graph-edge
                         (rebase (yuanxu-graph-edge-from e))
                         (rebase (yuanxu-graph-edge-to e))
                         (yuanxu-graph-edge-kind e)
                         (yuanxu-graph-edge-metadata e))
                        acc))
                with-contain c-edges)))))))

;; Build at the final path once. Replacing a nested root must not first build
;; at a temporary path and then clone every fact merely to restore its path.
(def (graph-rooted-at root root-node children metadata)
  (using ((root : :list) (root-node :~ yuanxu-graph-node?) (children : :list))
    (let loop ((rest children) (nodes-rev (list root-node)) (edges-rev '()))
    (if (null? rest)
      (yuanxu-graph/checked root (reverse nodes-rev) (reverse edges-rev) metadata)
      (let* ((child (car rest))
             (new-root (append root (list (yuanxu-graph-root-id child)))))
        (let-values (((next-nodes-rev next-edges-rev)
                      (graph-append-rebased-child! child new-root root nodes-rev edges-rev)))
          (loop (cdr rest) next-nodes-rev next-edges-rev)))))))

(def (yuanxu-graph-rooted identity payload (children : :list))
  (let (root (list identity))
    (graph-rooted-at root (yuanxu-graph-node root payload) children '())))

;; Index source positions once. A view retains every original fact in original
;; order, including repeated IDs; traversal order is not publication order.
(def (graph-root-position-index items identity-of)
  (using ((items : :list) (identity-of : :procedure))
    (let (index (make-hash-table))
    (let loop ((rest items) (position 0))
      (if (null? rest)
        index
        (let* ((value (car rest))
               (identity (identity-of value)))
          (hash-put! index identity
            (cons (cons position value) (or (hash-get index identity) '())))
          (loop (cdr rest) (+ position 1))))))))

(def (graph-root-indexed-values identities index)
  (using ((identities : :list) (index :~ hash-table?))
    (let (rows
         (foldl (lambda (identity found)
                  (foldl cons found (or (hash-get index identity) '())))
                '() identities))
    (map cdr (list-sort (lambda (left right) (< (car left) (car right))) rows)))))

(def (graph-root-view/indexed value root outgoing nodes edges)
  (using ((value :~ yuanxu-graph?) (outgoing :~ hash-table?) (nodes :~ hash-table?) (edges :~ hash-table?))
    (if (null? (graph-adjacency-ref outgoing root))
    (let ((bucket (hash-get nodes root)))
      (yuanxu-graph/checked root
        (if (and (pair? bucket) (null? (cdr bucket)))
          (list (cdar bucket))
          (graph-root-indexed-values (list root) nodes))
        '()
        (yuanxu-graph-metadata value)))
    (let (reachable (walk-adjacency/indexed outgoing (list root)))
      ;; Every outgoing target is visited, even for cycles or shared descendants.
      ;; Edge buckets therefore select exactly the former two-ended filter.
      (yuanxu-graph/checked root
        (graph-root-indexed-values reachable nodes)
        (graph-root-indexed-values reachable edges)
        (yuanxu-graph-metadata value))))))

(def (yuanxu-graph-root-children (value :~ yuanxu-graph?))
  (let* ((outgoing
           (edge-pairs->outgoing-index (yuanxu-graph-edge-pairs value)))
         (children (graph-adjacency-ref outgoing (yuanxu-graph-id value))))
    (if (null? children)
      '()
      ;; These indexes are invocation-local. No graph is retained by a global
      ;; cache, and no child repeats a scan of unrelated parent facts.
      (let ((nodes (graph-root-position-index (yuanxu-graph-nodes value)
                                             yuanxu-graph-node-id))
            (edges (graph-root-position-index (yuanxu-graph-edges value)
                                             yuanxu-graph-edge-from)))
        (map (lambda (id) (graph-root-view/indexed value id outgoing nodes edges))
             children)))))

(def (yuanxu-graph-root-ref (items : :list) identity)
  (find (lambda (value) (equal? (yuanxu-graph-root-id value) identity)) items))

(def (yuanxu-graph-root-replace (value :~ yuanxu-graph?) payload (children : :list))
  (let ((root-node (graph-root-node value)))
    (graph-rooted-at
     (yuanxu-graph-id value)
     (yuanxu-graph-node (yuanxu-graph-node-id root-node)
                        payload
                        (yuanxu-graph-node-metadata root-node))
     children
     (yuanxu-graph-metadata value))))

(def (yuanxu-graph-root-replace-payload (value :~ yuanxu-graph?) payload)
  (let* ((root (yuanxu-graph-id value))
         (next-nodes
          (let loop ((rest (yuanxu-graph-nodes value)) (acc '()) (replaced? #f))
            (if (null? rest)
              (reverse acc)
              (let ((node (car rest)))
                (if (and (not replaced?) (equal? (yuanxu-graph-node-id node) root))
                  (loop (cdr rest)
                        (cons (yuanxu-graph-node root payload (yuanxu-graph-node-metadata node)) acc)
                        #t)
                  (loop (cdr rest) (cons node acc) replaced?)))))))
    (yuanxu-graph/checked root next-nodes (yuanxu-graph-edges value) (yuanxu-graph-metadata value))))

;;; A matched ancestor owns its entire subtree; do not apply again below it.
;;; Unaffected branches retain their native object instead of allocating a new
;;; graph and rebasing identical paths during every ordered contribution.
(def (yuanxu-graph-root-transform (value :~ yuanxu-graph?) identity (transform : :procedure))
  (def root (yuanxu-graph-id value))
  (if (equal? (if (list? identity) root (yuanxu-graph-root-id value))
              identity)
    (transform value)
    (let* ((all-edges (yuanxu-graph-edges value))
           (all-nodes (yuanxu-graph-nodes value)))
      ;; Fast path: when targeting a direct leaf child (no outgoing edges from
      ;; that child, and no non-leaf siblings need recursion), avoid extracting
      ;; every unaffected sibling as a POO graph or rebuilding unchanged edges.
      (let* ((outgoing (edge-pairs->outgoing-index (yuanxu-graph-edge-pairs value)))
             (child-ids (graph-adjacency-ref outgoing root)))
        (if (null? child-ids)
          value
          (let* ((all-leaf-children?
                  (andmap (lambda (cid) (null? (graph-adjacency-ref outgoing cid)))
                          child-ids))
                 (matching-ids
                  (filter (lambda (cid)
                            (equal? (if (list? identity) cid (last cid)) identity))
                          child-ids)))
            (if (and all-leaf-children? (null? matching-ids))
              value
              (if (and all-leaf-children?
                       (= (length matching-ids) 1))
                (let* ((target-id (car matching-ids))
                       (target-nodes
                        (filter (lambda (n) (equal? (yuanxu-graph-node-id n) target-id))
                                all-nodes)))
                  (if (= (length target-nodes) 1)
                    (let* ((orig-node (car target-nodes))
                           (child-graph
                            (yuanxu-graph/checked target-id target-nodes '() (yuanxu-graph-metadata value)))
                           (result (transform child-graph)))
                      (if (eq? child-graph result)
                        value
                        (let ((r-nodes (yuanxu-graph-nodes result))
                              (r-edges (yuanxu-graph-edges result))
                              (r-id (yuanxu-graph-id result)))
                          (if (and (equal? r-id target-id)
                                   (null? r-edges)
                                   (= (length r-nodes) 1)
                                   (equal? (yuanxu-graph-node-id (car r-nodes)) target-id))
                            ;; Leaf replaced by leaf at the exact same path:
                            ;; swap only that node and reuse all edges verbatim!
                            (let ((new-node (car r-nodes)))
                              (yuanxu-graph/checked
                               root
                               (map (lambda (n) (if (eq? n orig-node) new-node n)) all-nodes)
                               all-edges
                               (yuanxu-graph-metadata value)))
                            ;; General fallback when leaf grew descendants or changed id.
                            (let* ((children (yuanxu-graph-root-children value))
                                   (next (map (lambda (c)
                                                (if (equal? (yuanxu-graph-id c) target-id)
                                                  result c))
                                              children)))
                              (yuanxu-graph-root-replace
                               value (yuanxu-graph-root-payload value) next))))))
                    (let* ((children (yuanxu-graph-root-children value))
                           (changed? #f)
                           (next
                            (map (lambda (child)
                                   (let (result (yuanxu-graph-root-transform child identity transform))
                                     (unless (eq? child result) (set! changed? #t))
                                     result))
                                 children)))
                      (if changed?
                        (yuanxu-graph-root-replace value (yuanxu-graph-root-payload value) next)
                        value))))
                (let* ((children (yuanxu-graph-root-children value))
                       (changed? #f)
                       (next
                        (map (lambda (child)
                               (let (result (yuanxu-graph-root-transform child identity transform))
                                 (unless (eq? child result) (set! changed? #t))
                                 result))
                             children)))
                  (if changed?
                    (yuanxu-graph-root-replace value (yuanxu-graph-root-payload value) next)
                    value))))))))))

;;; Compare semantic facts, excluding POO identity and lazy slot caches.
(def (yuanxu-graph-root-snapshot (value :~ yuanxu-graph?))
  (list
   (yuanxu-graph-id value)
   (map (lambda (node)
          (list (yuanxu-graph-node-id node) (yuanxu-graph-node-payload node)))
        (yuanxu-graph-nodes value))
   (yuanxu-graph-edge-pairs value)))
