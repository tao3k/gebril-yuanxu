;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: Module System Loader Backend objects and lazy receipts.
;;; Invariant: this owner returns data and never activates product modules.

(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type validate)
        (only-in :clan/poo/mop make-instance)
        (only-in :std/list/list find)
        (only-in :tao3k/yuanxu/module-system/source/types ModuleSourceBinding)
        "types.ss"
        :tao3k/yuanxu/module-system/source/objects)

(export ModuleSourceBinding ModuleLoaderBackend
        LazyLoadPlan ModuleLoadReceipt
        yuanxu-module-static-loader
        yuanxu-module-loader-backend-supports?
        yuanxu-lazy-load-source-receipt
        yuanxu-make-lazy-load-plan
        yuanxu-force-lazy-load-plan
        yuanxu-module-load-source-receipt
        yuanxu-module-load-source-receipts
        yuanxu-module-load-receipt->alist)


;;; Boundary: wildcard source kind is explicit and does not inspect source values.
(def (yuanxu-module-loader-source-kind-matches? source-kind source-ref)
  (using ((source-kind : :symbol) (source-ref :~ object?))
    (if (or (eq? source-kind '*)
          (eq? source-kind (yuanxu-module-source-ref-kind source-ref)))
    #t #f)))

;;; Boundary: static loaders use source-ref equality, never path reads.
(def (yuanxu-module-static-loader-find-entry entries source-ref)
  (using ((entries : :list) (source-ref :~ object?))
    (find (lambda (entry)
          (yuanxu-module-source-ref=? (.get entry source) source-ref))
        entries)))

;;; Boundary: static loader handler returns a descriptor or false.
(def (yuanxu-module-static-loader-load entries source-ref)
  (using ((entries : :list) (source-ref :~ object?))
    (let (entry (yuanxu-module-static-loader-find-entry entries source-ref))
    (if entry
      (.get entry module)
      #f))))

;;; Boundary: static loaders are useful for manifests and tests before IO backends exist.
(def (yuanxu-module-static-loader (loader-name : :symbol) (source-kind : :symbol) (entries : :list))
  (make-instance ModuleLoaderBackend name: loader-name source-kind: source-kind
   load: (lambda (source-ref)
     (yuanxu-module-static-loader-load entries source-ref))
   metadata: (list (cons 'mode 'static)
         (cons 'entry-count (length entries)))))

;;; Boundary: support checks only source kind, not filesystem or registry state.
(def (yuanxu-module-loader-backend-supports? (backend :~ object?) (source-ref :~ object?)) => :boolean
  (yuanxu-module-loader-source-kind-matches?
   (.get backend source-kind)
   source-ref))

;;; Boundary: successful receipt records the backend that produced the descriptor.
(def (yuanxu-module-loaded-receipt backend source-ref module)
  (using ((backend :~ object?) (source-ref :~ object?) (module :~ object?))
    (make-instance ModuleLoadReceipt
   source: source-ref module: module
   backend-name: (.get backend name)
   loaded?: #t code: 'loaded
   metadata: (.get backend metadata))))

;;; Boundary: missing loader receipts remain data until callers request strict loading.
(def (yuanxu-module-missing-loader-receipt source-ref)
  (using (source-ref :~ object?)
    (make-instance ModuleLoadReceipt source: source-ref code: 'missing-loader
    messages: '("poo module source was not loaded by any backend"))))

;;; Boundary: lazy metadata marks the deferred state as disabled-by-default.
(def (yuanxu-lazy-loader-metadata backends metadata)
  (using ((backends : :list) (metadata : :list))
    (append
   (list (cons 'mode 'lazy)
         (cons 'enabled? #f)
         (cons 'forced? #f)
         (cons 'backend-count (length backends)))
   metadata)))

;;; Boundary: lazy receipts are explicit non-load evidence, not failures.
(def (yuanxu-lazy-load-source-receipt (backends : :list) (source-ref :~ object?) . maybe-metadata)
  (let (metadata
        (if (null? maybe-metadata) '() (car maybe-metadata)))
    (make-instance ModuleLoadReceipt source: source-ref code: 'deferred
      messages: '("poo module source loading is deferred until forced")
      metadata: (yuanxu-lazy-loader-metadata backends metadata))))

;;; Boundary: lazy plans preserve loader order but do not call loader handlers.
(def (yuanxu-make-lazy-load-plan (backends : :list) (source-ref :~ object?) . maybe-metadata)
  (let* ((metadata
          (if (null? maybe-metadata) '() (car maybe-metadata)))
         (receipt
          (yuanxu-lazy-load-source-receipt backends
                                             source-ref
                                             metadata)))
    (make-instance LazyLoadPlan source: source-ref backends: backends
      receipt: receipt metadata: metadata)))

;;; Boundary: forcing returns a new plan value and leaves the deferred plan intact.
(def (yuanxu-force-lazy-load-plan (lazy-plan :~ object?))
  (let (receipt
        (yuanxu-module-load-source-receipt
         (.get lazy-plan backends)
         (.get lazy-plan source)))
    (validate LazyLoadPlan (.cc lazy-plan forced?: #t receipt: receipt))))

;;; Boundary: backend attempts are ordered and stop at the first descriptor.
(def (yuanxu-module-load-source-receipt (backends : :list) (source-ref :~ object?))
  (cond
   ((null? backends)
    (yuanxu-module-missing-loader-receipt source-ref))
   ((not (yuanxu-module-loader-backend-supports? (car backends) source-ref))
    (yuanxu-module-load-source-receipt (cdr backends) source-ref))
   (else
    (let (module ((.get (car backends) load) source-ref))
      (if module
        (yuanxu-module-loaded-receipt (car backends) source-ref module)
        (yuanxu-module-load-source-receipt (cdr backends) source-ref))))))

;;; Boundary: module load source receipts is the policy-visible edge for
;;; module-system behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
(def (yuanxu-module-load-source-receipts (backends : :list) (source-refs : :list))
  (if (null? source-refs)
    '()
    (cons (yuanxu-module-load-source-receipt backends (car source-refs))
          (yuanxu-module-load-source-receipts backends (cdr source-refs)))))

;;; Boundary: receipt projection is stable evidence for doctors and user tooling.
;;; A backend result is an opaque POO Module; only its name slot is observed.
(def (yuanxu-module-load-receipt->alist (receipt :~ object?))
  (let (module (.get receipt module))
    (list
     (cons 'source
           (yuanxu-module-source-ref->alist
            (.get receipt source)))
     (cons 'module (if module (.ref module 'name) #f))
     (cons 'backend-name (.get receipt backend-name))
     (cons 'loaded? (.get receipt loaded?))
     (cons 'code (.get receipt code))
     (cons 'messages (.get receipt messages))
     (cons 'metadata (.get receipt metadata)))))
