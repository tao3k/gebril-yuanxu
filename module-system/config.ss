;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Runtime Module System interface configuration. Product identity and policy are
;;; supplied by the caller; gerbil-poo owns effective Slot metadata.
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type validate)
        (only-in :std/list/list append-map)
        (only-in :clan/poo/object/read-projection
                 make-owned-method-check call-with-owned-read-method-checks)
        (only-in :tao3k/yuanxu/module-system/types ModuleAuthoringProfileContract
                 ModuleSourceRoleContract))

(export yuanxu-module-kind=?
        yuanxu-module-object-ref/default
        yuanxu-module-object->alist
        yuanxu-module-interface-schema-index
        make-module-interface
        yuanxu-module-interface-id
        yuanxu-module-interface-schemas
        yuanxu-module-interface-schema-spec
        yuanxu-module-interface-authoring
        yuanxu-module-interface-metadata)

(def (yuanxu-module-kind=? value expected) => :boolean
  (if (cond
       ((and (string? value) (string? expected))
        (string=? value expected))
       (else (equal? value expected)))
    #t #f))

(def (yuanxu-module-object-ref/default object (slot-name : :symbol) default-value)
  (if (and (object? object) (.slot? object slot-name))
    (.ref object slot-name)
    default-value))

(def (yuanxu-module-object->alist value)
  (cond
   ((object? value)
    (map (lambda (name) (cons name (.ref value name))) (.all-slots value)))
   ((list? value) value)
   (else '())))

(def (yuanxu-module-interface-schema-index (schema-object :~ object?))
  (let ((index (make-hash-table))
        (slots (.ref schema-object 'effective-slots)))
      (for-each
       (lambda (slot-name)
         (let (option-id
               (if (symbol? slot-name)
                 (symbol->string slot-name)
                 slot-name))
           (when (hash-key? index option-id)
             (error "duplicate normalized Module Interface schema id"
                    option-id))
           (hash-put! index option-id (.ref slots slot-name))))
       (.all-slots slots))
    index))

(def profile-validation-checks
  (let* ((profile ModuleAuthoringProfileContract)
         (executor (.ref (.ref profile 'responsibilities) 'executor))
         (role-value (.ref ModuleSourceRoleContract 'value-contract)))
    (def (checks descriptor keys)
      (using ((descriptor :~ object?) (keys : :list))
        (map (lambda (key) (make-owned-method-check descriptor key (.ref descriptor key))) keys)))
    (append
      (checks profile '(.validate))
      (checks role-value '(.validation-fields prepared-validation))
      (append-map (cut checks <> '(.admit .classify .obligations prepared-value-action))
                  (list profile executor ModuleSourceRoleContract)))))
(def validate-authoring-profile (cut validate ModuleAuthoringProfileContract <>))

(def (make-module-interface (prototype :~ object?) interface-id-value (schema-object :~ object?)
                            metadata-value authoring-value)
  (let (admitted-authoring
        ;; Contributed validators and responsibility producers can create and
        ;; retain receipts before any Record predicate receives one.
        (call-with-owned-read-method-checks profile-validation-checks
          validate-authoring-profile authoring-value))
    (.o (:: @ (list prototype))
        id: interface-id-value
        schemas: schema-object
        authoring: admitted-authoring
        metadata: metadata-value)))

(def (yuanxu-module-interface-id (interface :~ object?))
  (.ref interface 'id))

(def (yuanxu-module-interface-schemas (interface :~ object?))
  (.ref interface 'schemas))

(def (yuanxu-module-interface-schema-spec (interface :~ object?) option-id)
  (let (index (.ref interface 'schema-index))
    (and (hash-table? index)
         (hash-get index option-id))))

(def (yuanxu-module-interface-authoring (interface :~ object?))
  (.ref interface 'authoring))

(def (yuanxu-module-interface-metadata (interface :~ object?))
  (.ref interface 'metadata))
