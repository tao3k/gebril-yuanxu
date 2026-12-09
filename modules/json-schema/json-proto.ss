;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Contract: decode one JSON file into a partial POO prototype over a Record
;;; Contract's own effective slots and slot Types (design 11.72, layer L1).
;;; Invariant: this owner adds no merge rule. Layers compose only through the
;;; ordinary prototype parent list, where the left parent wins. An absent key
;;; defines no slot, so the value is inherited. Nothing is validated here;
;;; the final composition is admitted once by its Contract.
;;; Boundary: file bytes are read through module-source-read, the same source
;;; observation boundary as role files, never through ambient runtime IO.

(import :std/source
        (only-in :clan/poo/object
                 object? .+ .ref .slot? .all-slots make-object $constant-slot-spec $computed-slot-spec
                 NoApplicableMethod? NoApplicableMethod-slot)
        (only-in :clan/poo/mop <-json)
        (only-in :clan/poo/type validate)
        (only-in :clan/poo/support/json json<-string)
        (only-in :tao3k/yuanxu/module-system/source/observations module-source-read))
(export json-proto json-proto-at json-proto-datum json-proto-text)

;; A JSON Pointer token escapes "~" and "/" (RFC 6901).
(def (pointer-escape (key : :string))
  (let (out (open-output-string))
    (string-for-each
     (lambda (c)
       (case c
         ((#\~) (display "~0" out))
         ((#\/) (display "~1" out))
         (else (write-char c out))))
     key)
    (get-output-string out)))
(def (pointer-child (pointer : :string) (key : :string))
  (string-append pointer "/" (pointer-escape key)))

(def (type-sexp type)
  (if (and (object? type) (.slot? type 'sexp)) (.ref type 'sexp) '<untyped>))

;; The diagnostic keeps the evidence an author needs to find the datum:
;; source path, JSON Pointer, slot name and the expected Type sexp.
(def (refuse message source pointer slot type . detail)
  (apply error (string-append "json-proto: " message)
         (list 'source source) (list 'pointer (if (string=? pointer "") "/" pointer))
         (list 'slot slot) (list 'type (type-sexp type))
         detail))

(def (record-type? type)
  (and (object? type) (.slot? type 'effective-slots) (.slot? type 'proto)))
(def (monomorphic-type? type)
  (let (sexp (type-sexp type))
    (and (pair? sexp) (eq? (car sexp) 'MonomorphicObject))))

(def (sorted-keys table)
  (list-sort string<? (hash-keys table)))

;; The inherited value of SLOT, or the fallback when no parent defines it.
;; Only the genuine absence of this slot is a fallback; any other failure
;; of a parent remains a source error.
(def (inherited-or superfun slot fallback)
  (try (superfun)
       (catch (NoApplicableMethod? cause)
         (if (eq? (NoApplicableMethod-slot cause) slot) (fallback) (raise cause)))))

(def (empty-object) (make-object slots: '() supers: '() defaults: '()))

;; The starting value of a Record entry no parent defines. Only the Contract's
;; declared `default:` slots are present: the Record proto also materializes
;; empty objects for absent nested Records, which would make an optional field
;; look set.
(def (record-defaults type)
  (let (slots (.ref type 'effective-slots))
    (make-object
     slots: (let loop ((names (.all-slots slots)) (rows '()))
              (cond
               ((null? names) (reverse rows))
               ((let (descriptor (.ref slots (car names)))
                  (and (.slot? descriptor 'default) (not (void? (.ref descriptor 'default)))))
                (loop (cdr names)
                      (cons (cons (car names)
                                  ($constant-slot-spec (.ref (.ref slots (car names)) 'default)))
                            rows)))
               (else (loop (cdr names) rows))))
     supers: '() defaults: '())))

(def (decode-leaf type value source pointer slot)
  (try (validate type (<-json type value))
       (catch (e)
         (refuse "value does not satisfy the slot Type" source pointer slot type
                 (list 'cause (if (error? e) (error-message e) e))))))

;; One partial prototype of a Record-like Contract.
(def (record-proto contract datum source pointer)
  (unless (hash-table? datum)
    (refuse "expected a JSON object" source pointer '<object> contract))
  (let (slots (.ref contract 'effective-slots))
    (make-object
     slots: (map (lambda (key)
                   (let ((slot (string->symbol key))
                         (child (pointer-child pointer key)))
                     (unless (.slot? slots slot)
                       (refuse "unknown slot" source child slot contract))
                     (let (descriptor (.ref slots slot))
                       (when (and (.slot? descriptor 'constant) (.ref descriptor 'constant))
                         (refuse "slot is constant and cannot be set from data"
                                 source child slot contract))
                       (unless (.slot? descriptor 'type)
                         (refuse "slot declares no Type" source child slot contract))
                       (cons slot (slot-spec (.ref descriptor 'type) (hash-ref datum key)
                                             source child slot)))))
                 (sorted-keys datum))
     supers: '() defaults: '())))

(def (slot-spec type datum source pointer slot)
  (cond
   ((monomorphic-type? type) (entries-spec type datum source pointer slot))
   ((record-type? type) (nested-spec type datum source pointer slot))
   (else ($constant-slot-spec (decode-leaf type datum source pointer slot)))))

;; A Record-typed slot refines the inherited value; sibling fields survive.
(def (nested-spec type datum source pointer slot)
  (let (nested (record-proto type datum source pointer))
    ($computed-slot-spec
     (lambda (self superfun)
       (.+ (inherited-or superfun slot (lambda () (record-defaults type))) nested)))))

;; A MonomorphicObject slot is refined per key. An existing entry is refined;
;; a new entry starts from the element Type's declared default: slots only.
(def (entries-spec type datum source pointer slot)
  (unless (hash-table? datum)
    (refuse "expected a JSON object" source pointer slot type))
  (let* ((element (.ref type 'type))
         (entries
          (map (lambda (key)
                 (let (child (pointer-child pointer key))
                   (cons (string->symbol key)
                         (if (record-type? element)
                           (cons 'refine (record-proto element (hash-ref datum key) source child))
                           (cons 'replace (decode-leaf element (hash-ref datum key)
                                                       source child slot))))))
               (sorted-keys datum))))
    ($computed-slot-spec
     (lambda (self superfun)
       (let (inherited (inherited-or superfun slot empty-object))
         (.+ inherited
             (make-object
              slots: (map (lambda (entry)
                            (let ((key (car entry)) (kind (cadr entry)) (value (cddr entry)))
                              (cons key
                                    ($constant-slot-spec
                                     (if (eq? kind 'refine)
                                       (.+ (if (.slot? inherited key)
                                             (.ref inherited key)
                                             (record-defaults element))
                                           value)
                                       value)))))
                          entries)
              supers: '() defaults: '())))))))

;; json-proto-datum
;;   : (-> RecordType JsonObject [source: String] Prototype)
;;   | doc m%
;;       Decode an already parsed JSON object (hash table with string keys)
;;       into a partial prototype. SOURCE labels diagnostics only.
;;     %
(def (json-proto-datum contract datum source: (source "<datum>"))
  (record-proto contract datum source ""))

;; json-proto-text
;;   : (-> RecordType String [source: String] Prototype)
(def (json-proto-text contract (text : :string) source: (source "<text>"))
  (json-proto-datum contract
                    (try (json<-string text)
                         (catch (e)
                           (refuse "invalid JSON" source "" '<json> contract
                                   (list 'cause (if (error? e) (error-message e) e)))))
                    source: source))

;; json-proto-at
;;   : (-> RecordType String String Prototype)
;;   | doc m%
;;       Read PATH, resolved against DIRECTORY, through the Core source
;;       observation boundary and decode it into a partial prototype of
;;       CONTRACT. An absolute PATH ignores DIRECTORY.
;;     %
(def (json-proto-at contract (path : :string) (directory : :string))
  (let* ((file (path-expand path directory))
         (text (module-source-read file)))
    (unless (string? text)
      (error "json-proto: source read did not produce text" file))
    (json-proto-text contract text source: file)))

;; json-proto
;;   : (syntax RecordType Path)
;;   | doc m%
;;       (json-proto Contract "./layer.json") resolves the path against the
;;       directory of the source file that contains the form, so authors never
;;       write path-expand or this-source-file. It expands to json-proto-at
;;       and adds no other behavior.
;;     %
(defsyntax (json-proto stx)
  (syntax-case stx ()
    ((_ contract path)
     (let (directory (stx-source-directory stx))
       (unless directory
         (raise-syntax-error #f "json-proto has no source location; use json-proto-at" stx))
       (with-syntax ((directory directory))
         #'(json-proto-at contract path 'directory))))))
