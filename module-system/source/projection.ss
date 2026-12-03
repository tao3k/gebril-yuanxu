;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Pure source graph and existing lazy-plan projection; never forces a backend.
(import :tao3k/yuanxu/module-system/source/objects
        :tao3k/yuanxu/module-system/loader/objects
        :tao3k/yuanxu/graph/interface)
(export yuanxu-module-source-refs->lazy-load-plans
        yuanxu-module-auto-import-root-identity
        yuanxu-module-auto-import-entry-node
        yuanxu-module-auto-imports-node
        yuanxu-module-auto-imports-resolve
        yuanxu-module-auto-imports-result-source-refs)

(def (yuanxu-module-source-refs->lazy-load-plans/rev backends source-refs metadata plans-rev)
  (using ((backends :- :list) (source-refs :- :list) (metadata :- :list) (plans-rev :- :list))
    (if (null? source-refs)
    plans-rev
    (yuanxu-module-source-refs->lazy-load-plans/rev
     backends
     (cdr source-refs)
     metadata
     (cons (yuanxu-make-lazy-load-plan backends
                                          (car source-refs)
                                          metadata)
           plans-rev)))))

(def (yuanxu-module-source-refs->lazy-load-plans (backends : :list) (source-refs : :list) (metadata : :list))
  (reverse
   (yuanxu-module-source-refs->lazy-load-plans/rev
    backends
    source-refs
    metadata
    '())))

;;; Boundary: tree loading remains lazy data until callers force a plan.
;;; Boundary: auto-import plans are POO nodes over source refs, not evaluator IO.
;; : YuanxuModuleAutoImportRootIdentity
(def yuanxu-module-auto-import-root-identity 'auto-imports)

;;; Boundary: loader alist ref default is the policy-visible edge for module-
;;; system behavior, keeping validation, lookup, or projection responsibilities
;;; centralized for callers.
(def (yuanxu-loader-alist-ref/default entries key default-value)
  (using ((entries : :list) (key : :symbol))
    (let (entry (assoc key entries))
    (if entry (cdr entry) default-value))))

;;; Boundary: each source ref is an importable entrypoint node.
(def (yuanxu-module-auto-import-entry-node (source-ref :~ yuanxu-module-source-ref?))
  (let* ((metadata (yuanxu-module-source-ref-metadata source-ref))
         (entrypoint-role
          (yuanxu-loader-alist-ref/default metadata 'entrypoint-role #f))
         (tree-kind
          (yuanxu-loader-alist-ref/default metadata 'kind #f)))
    (yuanxu-graph-rooted
     (yuanxu-module-source-ref-value source-ref)
     (list (cons 'source-ref source-ref)
           (cons 'entrypoint-role entrypoint-role)
           (cons 'tree-kind tree-kind)
           (cons 'allowed-responsibilities
                 (yuanxu-loader-alist-ref/default
                  metadata
                  'allowed-responsibilities
                  '()))
           (cons 'denied-responsibilities
                 (yuanxu-loader-alist-ref/default
                  metadata
                  'denied-responsibilities
                  '()))
           (cons 'enabled? #t))
     '())))

;;; Boundary: auto-import roots are POO graphs so extensions can remove entries.
(def (yuanxu-module-auto-imports-node (source-refs : :list))
  (yuanxu-graph-rooted
   yuanxu-module-auto-import-root-identity
   '((namespace . auto-imports))
   (map yuanxu-module-auto-import-entry-node source-refs)))

;;; Boundary: disabling an auto import is a regular node-remove contribution.
(def (yuanxu-module-auto-imports-resolve (source-refs : :list) (contributions : :list))
  (yuanxu-graph-resolve
   (yuanxu-module-auto-imports-node source-refs)
   contributions))

(def (yuanxu-module-auto-import-entry-source-ref entry-node)
  (using (entry-node :~ yuanxu-graph?)
    (yuanxu-loader-alist-ref/default
   (yuanxu-graph-root-payload entry-node)
   'source-ref
   #f)))

;;; Boundary: resolved source refs are read after POO removals/extensions apply.
(def (yuanxu-module-auto-imports-result-source-refs (result :~ yuanxu-graph-result?))
  (let (root (yuanxu-graph-result-root result))
    (map yuanxu-module-auto-import-entry-source-ref
         (yuanxu-graph-root-children root))))

