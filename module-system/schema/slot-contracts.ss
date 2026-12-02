;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: reusable POO slot schemas for module Type/Contract owners.
;;; Invariant: schemas are ordinary POO values; alists exist only as receipts.

(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type Type Type. validate Record))

(export yuanxu-contract-value-type
        yuanxu-contract-slot
        yuanxu-contract-slot-key
        yuanxu-contract-slot-name
        yuanxu-contract-slot-type
        yuanxu-contract-slot-report-kind
        yuanxu-contract-slot-predicate-key
        yuanxu-contract-slot-required?
        yuanxu-contract-slot-metadata
        yuanxu-object-contract
        yuanxu-object-contract-key
        yuanxu-object-contract-owner
        yuanxu-object-contract-object-kind
        yuanxu-object-contract-slots
        yuanxu-object-contract-metadata
        yuanxu-contract-slot->alist
        yuanxu-object-contract->alist
        yuanxu-contract-check-slot!)

;; report-kind is receipt metadata only.  Runtime admission always dispatches
;; through the Type protocol and never through this symbolic label.
(def (yuanxu-contract-value-type (identity : :symbol) (predicate : :procedure) (report-kind : :symbol)
                                   . maybe-predicate-key)
  (.cc Type.
       'identity identity
       'sexp identity
       '.element? predicate
       'report-kind report-kind
       'predicate-key
       (if (null? maybe-predicate-key) identity (car maybe-predicate-key))))

(def (yuanxu-contract-slot key-value (slot-value : :symbol) value-type-value
                             required-value metadata-value)
  (validate Type value-type-value)
  (.o kind: 'yuanxu.contract.slot-schema
      key: key-value
      slot: slot-value
      value-type: value-type-value
      required?: (if required-value #t #f)
      metadata: metadata-value))

(def (yuanxu-contract-slot-name (slot-contract :~ object?))
  (.ref slot-contract 'slot))

(def (yuanxu-contract-slot-key (slot-contract :~ object?))
  (.ref slot-contract 'key))

(def (yuanxu-contract-slot-type (slot-contract :~ object?))
  (.ref slot-contract 'value-type))

(def (yuanxu-contract-slot-report-kind (slot-contract :~ object?))
  (let (type (yuanxu-contract-slot-type slot-contract))
    (if (.slot? type 'report-kind) (.ref type 'report-kind) 'Type)))

(def (yuanxu-contract-slot-predicate-key (slot-contract :~ object?))
  (let (type (yuanxu-contract-slot-type slot-contract))
    (if (.slot? type 'predicate-key) (.ref type 'predicate-key) 'poo-type)))

(def (yuanxu-contract-slot-required? slot-contract) => :boolean
  (if (.ref slot-contract 'required?) #t #f))

(def (yuanxu-contract-slot-metadata (slot-contract :~ object?))
  (.ref slot-contract 'metadata))

;; Record owns required/optional presence and recursive Type normalization.
;; Extend its runtime membership protocol with the domain predicate. Its inherited
;; Class validator rechecks that predicate on the final normalized receiver.
(def (yuanxu-object-contract identity-value owner-value object-kind-value (predicate-value : :procedure)
                             (schemas : :list) metadata-value)
  (let (fields
         (apply Record
           (apply append
             (map (lambda (schema)
                    (list (make-keyword (yuanxu-contract-slot-name schema))
                          (list (yuanxu-contract-slot-type schema)
                                optional: (not (yuanxu-contract-slot-required? schema)))))
                  schemas))))
    (.o inherit: (list fields)
        identity: identity-value
        owner: owner-value
        object-kind: object-kind-value
        slot-schemas: schemas
        metadata: metadata-value
        (.element? (inherited)
          (lambda (candidate)
            (and ((inherited) candidate) (predicate-value candidate)))))))

(def (yuanxu-object-contract-key (contract :~ object?))
  (.ref contract 'identity))

(def (yuanxu-object-contract-owner (contract :~ object?))
  (.ref contract 'owner))

(def (yuanxu-object-contract-object-kind (contract :~ object?))
  (.ref contract 'object-kind))

(def (yuanxu-object-contract-slots (contract :~ object?))
  (let* ((schemas (.ref contract 'slot-schemas))
         (effective (.ref contract 'effective-slots))
         (slot-names (.all-slots effective))
         (schema-names (map yuanxu-contract-slot-name schemas)))
    ;; Receipts must describe the current runtime Slot types and optional policy.
    ;; A runtime field addition also needs receipt metadata; refuse incomplete
    ;; projection rather than publishing stale type facts from an ancestor.
    (unless (and (= (length schemas) (length slot-names))
                 (andmap (cut memq <> schema-names) slot-names))
      (error "runtime contract fields require complete receipt metadata"))
    (map (lambda (schema)
           (let* ((field (.ref effective (yuanxu-contract-slot-name schema)))
                  (value-type (.ref field 'type))
                  (required? (not (.ref field 'optional))))
             ;; Reuse an unchanged immutable POO fact. Still read the receiver's
             ;; effective native fields on every projection: child refinements
             ;; and incomplete metadata must never inherit a cached verdict.
             (if (and (eq? (yuanxu-contract-slot-type schema) value-type)
                      (eq? (yuanxu-contract-slot-required? schema) required?))
               schema
               (.cc schema 'value-type value-type 'required? required?)))) schemas)))

(def (yuanxu-object-contract-metadata (contract :~ object?))
  (.ref contract 'metadata))

(def (yuanxu-contract-slot->alist (slot-contract :~ object?))
  (list (cons 'key (yuanxu-contract-slot-key slot-contract))
        (cons 'slot (yuanxu-contract-slot-name slot-contract))
        (cons 'value-kind
              (yuanxu-contract-slot-report-kind slot-contract))
        (cons 'predicate (yuanxu-contract-slot-predicate-key slot-contract))
        (cons 'required? (yuanxu-contract-slot-required? slot-contract))
        (cons 'metadata (yuanxu-contract-slot-metadata slot-contract))))

(def (yuanxu-object-contract->alist (contract :~ object?))
  (list (cons 'key (yuanxu-object-contract-key contract))
        (cons 'owner (yuanxu-object-contract-owner contract))
        (cons 'object-kind (yuanxu-object-contract-object-kind contract))
        (cons 'slots
              (map yuanxu-contract-slot->alist
                   (yuanxu-object-contract-slots contract)))
        (cons 'metadata (yuanxu-object-contract-metadata contract))))

(def (yuanxu-contract-check-slot! (slot-contract :~ object?) value)
  (validate (yuanxu-contract-slot-type slot-contract) value))
