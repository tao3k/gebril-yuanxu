;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: immutable feature manifest values with construction-only indexing;
;;; activation ordering and dependency resolution remain resolver-owned.
(import (only-in :std/list/list fold map)
        (only-in :std/hash/misc
                 hash-key?
                 hash-put!
                 hash-ref
                 make-hash-table-eq)
        (runtime: :clan/poo/object)
        :tao3k/yuanxu/composition/roles
        :tao3k/yuanxu/module-system/feature/model
        :tao3k/yuanxu/module-system/feature/resolver
        :tao3k/yuanxu/utilities/functional)

(export feature-manifest
        feature-manifest-bundle
        feature-manifest-bundle-ref
        require-feature-manifest-bundle-ref
        require-valid-feature-manifest-bundle
        defpoo-feature-manifest-bundle)

;; The hash is bundle-owned construction state.  The uninterned slot key keeps
;; it outside the stable POO extension contract while preserving O(1) lookup.
(def feature-manifest-index-storage-slot
  (gensym 'feature-manifest-index-storage))

(def (feature-manifest-index-object storage size)
  (using ((storage :~ hash-table?) (size : :integer))
    (object<-alist
   `((kind . feature-manifest-index)
     (size . ,size)
     (,feature-manifest-index-storage-slot . ,storage)))))

(def (feature-manifest-index-ref index feature-id)
  (using ((index :~ object?) (feature-id : :symbol))
    (hash-ref (.ref index feature-manifest-index-storage-slot)
            feature-id
            #f)))

(def (feature-manifest (descriptor :~ object?))
  (object<-alist
   `((kind . feature-manifest)
     (schema-version . ,(.ref descriptor 'schema-version))
     (feature-id . ,(.ref descriptor 'feature-id))
     (owner-module-id . ,(.ref descriptor 'owner-module-id))
     (category . ,(.ref descriptor 'category))
     (requires . ,(.ref descriptor 'requires))
     (optional-requires . ,(.ref descriptor 'optional-requires))
     (conflicts . ,(.ref descriptor 'conflicts))
     (option-schemas . ,(.ref descriptor 'option-schemas))
     (components . ,(.ref descriptor 'components))
     (policy-contributions . ,(.ref descriptor 'policy-contributions))
     (strategy-contributions . ,(.ref descriptor 'strategy-contributions))
     (adapter-requirements . ,(.ref descriptor 'adapter-requirements))
     (projections . ,(.ref descriptor 'projections)))))

(def (feature-manifest-option-diagnostics manifest diagnostics)
  (using ((manifest :~ object?) (diagnostics : :list))
    (let ((feature-id (.ref manifest 'feature-id))
        (seen (make-hash-table-eq)))
    (let loop ((schemas (.ref manifest 'option-schemas))
               (diagnostics diagnostics))
      (match schemas
        ([schema . rest]
         (let ((option-id (.ref schema 'option-id)))
           (if (hash-key? seen option-id)
             (loop rest
                   (cons (feature-diagnostic
                          'duplicate-option-schema
                          feature-id
                          option-id
                          'option-ids-must-be-unique-within-a-feature)
                         diagnostics))
             (begin
               (hash-put! seen option-id #t)
               (loop rest diagnostics)))))
        ([] diagnostics))))))

;;; Construction fold owns the only index mutation; the accumulator remains a
;;; plain value carrying manifests, diagnostics, and the unique identity count.
(def (feature-manifest-fold-step storage descriptor state)
  (using ((storage :~ hash-table?) (descriptor :~ object?) (state : :list))
    (let* ((manifests (car state))
         (diagnostics (cadr state))
         (index-size (caddr state))
         (manifest (feature-manifest descriptor))
         (feature-id (.ref manifest 'feature-id))
         (new-identity? (not (hash-key? storage feature-id))))
    (when new-identity?
      (hash-put! storage feature-id manifest))
    (list (cons manifest manifests)
          (feature-manifest-option-diagnostics manifest diagnostics)
          (if new-identity? (+ index-size 1) index-size)))))

(def (feature-manifests+diagnostics descriptors)
  (using (descriptors : :list)
    (let* ((storage (make-hash-table-eq))
         (state
          (fold
           (lambda (descriptor state)
             (feature-manifest-fold-step storage descriptor state))
           (list '() '() 0)
           descriptors)))
    (values (reverse (car state))
            (reverse (cadr state))
            (feature-manifest-index-object storage (caddr state))))))

(def (feature-manifest-bundle (bundle-id : :symbol) (descriptors : :list))
  (let-values (((manifests structural-diagnostics manifest-index)
                (feature-manifests+diagnostics descriptors)))
    (let* ((selections (map feature-selection descriptors))
           (profile (feature-profile bundle-id selections))
           (activation-plan (resolve-feature-profile profile))
           (diagnostics
            (append (.ref activation-plan 'diagnostics)
                    structural-diagnostics))
           (status (if (null? diagnostics) 'ready 'rejected)))
      (object<-alist
       `((kind . feature-manifest-bundle)
         (schema-version . 1)
         (bundle-id . ,bundle-id)
         (descriptors . ,descriptors)
         (manifests . ,manifests)
         (manifest-index . ,(if (eq? status 'ready)
                              manifest-index
                              #f))
         (activation-plan . ,activation-plan)
         (feature-ids . ,(.ref activation-plan 'feature-ids))
         (status . ,status)
         (accepted? . ,(eq? status 'ready))
         (diagnostics . ,diagnostics))))))

(def (feature-manifest-bundle-ref (bundle :~ object?) (feature-id : :symbol))
  (let ((index (.ref bundle 'manifest-index)))
    (if index
      (feature-manifest-index-ref index feature-id)
      (error "cannot query rejected feature manifest bundle"
             (.ref bundle 'bundle-id)
             (.ref bundle 'diagnostics)))))

(def (require-feature-manifest-bundle-ref (bundle :~ object?) (feature-id : :symbol))
  (or (feature-manifest-bundle-ref bundle feature-id)
      (error "feature manifest not found in bundle"
             (.ref bundle 'bundle-id)
             feature-id)))

(def (require-valid-feature-manifest-bundle (bundle :~ object?))
  (if (.ref bundle 'accepted?)
    bundle
    (error "feature manifest bundle rejected"
           (.ref bundle 'bundle-id)
           (.ref bundle 'diagnostics))))

;; defpoo-feature-manifest-bundle
;;   : (-> Identifier Clauses FeatureManifestBundleBinding)
;;   | doc m%
;;       Bind a validated, indexed bundle from feature descriptors.
;;
;;       # Examples
;;
;;       ```scheme
;;       (defpoo-feature-manifest-bundle bundle
;;         (bundle-id app) (features cache logging))
;;       ;; => binds bundle
;;       ```
;;     %
(defrules defpoo-feature-manifest-bundle (bundle-id features)
  ((_ binding
      (bundle-id semantic-id)
      (features descriptor ...))
   (def binding
     (feature-manifest-bundle semantic-id
                              (list descriptor ...)))))
