;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Reusable indexed POO family layout for large, stable object families.

(import (runtime: :clan/poo/object)
        "funcs.ss")

(export #t)

(def (poo-indexed-family (family-name : :symbol) (source-tag : :symbol) (slot-names : :list))
  (let* ((slot-vector-value (list->vector slot-names))
         (slot-index-value (poo-object-family-position-index slot-names))
         (slot-count-value (vector-length slot-vector-value)))
    (.o (kind 'poo-indexed-family)
        (name family-name)
        (source source-tag)
        (slots slot-vector-value)
        (slot-index slot-index-value)
        (slot-count slot-count-value))))

(def (poo-indexed-family-slot-index (family-object :~ object?) (slot-name : :symbol))
  (hash-get (.ref family-object 'slot-index) slot-name))

(def (poo-indexed-family-object (family-object :~ object?) (items : :list))
  (let* ((values-vector-value (list->vector items))
         (slot-count-value (.ref family-object 'slot-count)))
    (if (= (vector-length values-vector-value) slot-count-value)
      (.o (kind 'poo-indexed-family-object)
          (family family-object)
          (values values-vector-value))
      (error "indexed family object value count mismatch"
             (vector-length values-vector-value)
             slot-count-value))))

(def (poo-indexed-family-ref (family-object :~ object?) (object :~ object?) (slot-name : :symbol) default-value)
  (let (index-value
        (poo-indexed-family-slot-index family-object slot-name))
    (if (and index-value (eq? (.ref object 'family) family-object))
      (vector-ref (.ref object 'values) index-value)
      default-value)))

(def (poo-indexed-family-named-slot-lens (family-object :~ object?)
                                          (slot-name : :symbol)
                                          (descriptor-name : :symbol))
  (let (index-value
        (poo-indexed-family-slot-index family-object slot-name))
    (.o (kind 'poo-indexed-family-slot-lens)
        (family family-object)
        (slot slot-name)
        (name descriptor-name)
        (index index-value))))

(def (poo-indexed-family-slot-lens (family-object :~ object?) (slot-name : :symbol))
  (poo-indexed-family-named-slot-lens
   family-object
   slot-name
   slot-name))

(def (poo-indexed-family-lenses (family-object :~ object?) (specs : :list))
  (list->vector
   (map (lambda (spec)
          (poo-indexed-family-named-slot-lens
           family-object
           (car spec)
           (cdr spec)))
        specs)))

(def (poo-indexed-family-slot-lens-ref (lens :~ object?) (object :~ object?) default-value)
  (if (eq? (.ref object 'family) (.ref lens 'family))
    (vector-ref (.ref object 'values) (.ref lens 'index))
    default-value))

(def (poo-indexed-family-project-descriptors (family-object :~ object?)
                                             (object :~ object?)
                                             (lenses : :vector)
                                             (descriptor-builder : :procedure))
  (list->vector
   (map (lambda (lens)
          (descriptor-builder
           family-object
           (.ref lens 'name)
           (poo-indexed-family-slot-lens-ref lens object #f)))
        (vector->list lenses))))

(def (poo-indexed-family-project-objects (family-object :~ object?) (object :~ object?) (lenses : :vector))
  (poo-indexed-family-project-descriptors
   family-object
   object
   lenses
   (lambda (family descriptor-name value)
     (let ((family-value family)
           (descriptor-value value))
       (.o (kind 'poo-indexed-family-descriptor)
           (family family-value)
           (name descriptor-name)
           (value descriptor-value))))))
