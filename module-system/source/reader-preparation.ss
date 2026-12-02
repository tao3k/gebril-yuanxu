;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Maintain exact source preparations and transfer admitted role contexts.
(import (only-in :clan/poo/object .cc .ref .ref/cached object?
                 object-instantiated? object-construction-current?
                 require-object-instance-route!)
        (only-in :clan/poo/object/slot-observation without-observation)
        (only-in :clan/poo/object/read-projection owned-read-function-scope?)
        :tao3k/yuanxu/module-system/source/admission
        :tao3k/yuanxu/module-system/source/preparation
        :tao3k/yuanxu/module-system/source/objects
        :tao3k/yuanxu/module-system/source/reader-session
        :tao3k/yuanxu/module-system/source/reader-support
        :tao3k/yuanxu/module-system/source/import-provenance
        (only-in :tao3k/yuanxu/module-system/source/role-context transfer-role-context)
        (only-in :tao3k/yuanxu/module-system/building/source-closure for-each-build-module))
(export reader-enroll-candidate! reader-capture-input reader-input-origin
        reader-bind-input-state reader-input-state-current? reader-source-state-current?
        reader-add-input-guard! reader-derived-input reader-preparation-key
        reader-prepare-publication reader-check-preparation-policy!
        reader-prepare-public-dependency reader-for-each-kernel-context reader-role-transfer)

(def (reader-enroll-candidate! (session : reader-session) guard (input #f))
  (let (candidate ((reader-session-candidate session)))
    (when candidate
      (let* ((origin (and input (hash-get (reader-session-input-origins session) input)))
             (checker (and origin (source-preparation-checker origin)))
             (entry (if (source-preparation? guard) guard
                        ;; Preserve the enrolled procedure even if the origin
                        ;; registry later updates its invocation.
                        (make-source-preparation #f checker #f #f guard #f
                          (and checker (eq? checker guard) (source-preparation-ready? origin))))))
        (set! (candidate-support-guards candidate)
          (cons entry (candidate-support-guards candidate)))))))
(def (reader-capture-input (session : reader-session) value checker (path : :string) ready? state (kind : :symbol := 'origin))
  (def origin (capture-source-preparation value checker path ready? state))
  (if (eq? kind 'origin)
    ;; Constructor associations belong to this reader. The transferable
    ;; Context index has no keys for preparation objects.
    (hash-put! (reader-session-input-origins session) value origin)
    ;; Derived copies are bounded by path here. Link binds their exact
    ;; association before a later derivation can replace this last view.
    (hash-put! (reader-session-preparations session) (list 'derived (path-normalize path)) origin))
  value)
(def (reader-input-origin (session : reader-session) input (known-path #f))
  (and (object? input)
    (or (hash-get (reader-session-input-origins session) input)
        (let (path
               (or known-path
                   (and (object-instantiated? input)
                     (begin
                       (require-object-instance-route! input 'source-preparation)
                       (.ref/cached input 'path (lambda () #f))))))
          (and (string? path)
            (or (let (origin (hash-get (reader-session-preparations session) (list 'derived (path-normalize path))))
                  (and origin (eq? input (source-preparation-value origin)) origin))
                (let (context (hash-get (reader-session-tool-paths session) (path-normalize path)))
                  (and context (hash-get compiler-tool-inputs context)))))))))
(def (reader-bind-input-state (session : reader-session) input (path #f))
  (with-catch (lambda (_unsupported) #f)
    (lambda ()
      (without-observation
        (lambda ()
          (let (origin (reader-input-origin session input path))
            (and origin (eq? input (source-preparation-value origin))
                 (source-preparation-checker origin)
                 (lambda ()
                   (and (not (reader-session-refused? session)) (object-construction-current?)
                        (source-preparation-current? origin))))))))))
(def (reader-input-state-current? (session : reader-session) input) => :boolean
  (if (and (owned-read-function-scope?) (not (current-module-source-observer))
           (with-catch (lambda (_unsupported) #f)
             (lambda ()
               (without-observation
                 (lambda ()
                   (and (object-construction-current?)
                        (let (origin (reader-input-origin session input))
                          (and origin (eq? input (source-preparation-value origin))
                               (source-preparation-current? origin)))))))))
    #t #f))
(def (reader-source-state-current? (session : reader-session)) => :boolean
  (if (and (owned-read-function-scope?) (not (current-module-source-observer))
           (with-catch (lambda (_unsupported) #f)
             (lambda ()
               (without-observation
                 (lambda ()
                   (and (not (reader-session-refused? session)) (object-construction-current?)
                        (andmap source-preparation-current? (reader-session-guards session))))))))
    #t #f))
(def (reader-add-input-guard! (session : reader-session) (input :~ object?) (public-path #f))
  (def invoke (.ref input 'admit-current))
  (def origin (or (without-observation (lambda () (reader-input-origin session input)))
                   (make-source-preparation input #f #f #f #f #f #f)))
  (set! (source-preparation-invoke origin) invoke)
  (set! (source-preparation-public-path origin) public-path)
  (reader-session-add-guard! session origin)
  origin)
(def (reader-derived-input (session : reader-session) (prepared :~ object?) (source :~ yuanxu-module-source-ref?) (related #f))
  (def origin (without-observation (lambda () (reader-input-origin session prepared))))
  (def checker (and (reader-input-state-current? session prepared) (source-preparation-checker origin)))
  (def intact? (object-construction-current?))
  (def value (if related (.cc prepared 'source source 'source-dependencies related)
                 (.cc prepared 'source source)))
  (def actual (and intact? (object-construction-current?) checker))
  (def ready? (and origin (source-preparation-ready? origin)))
  (reader-capture-input session value actual (yuanxu-module-source-ref-value source) ready?
                 (and actual (module-source-input-state value actual ready?)) 'derived))
;; Reuse inert role/header projections within this reader's source epoch.
;; current! below checks the retained byte/package guards before EVERY use.
;; This does not retain an evaluated publication or skip macro/initializer
;; execution. Fresh SourceRef provenance is attached to the returned view.
(def (reader-preparation-key (session : reader-session) source)
  (unless (yuanxu-module-source-ref? source)
    (error "publication preparation requires a SourceRef" source))
  (let (metadata (yuanxu-module-source-ref-metadata source))
    (cons (yuanxu-module-source-ref-kind source)
                (cons (path-normalize (yuanxu-module-source-ref-value source))
                  (map (lambda (name) (assq name metadata))
                       '(module-id declaration-id module-root module-tree-root))))))
(def (reader-prepare-publication (session : reader-session) source)
  (let* ((key (reader-preparation-key session source))
         (previous (hash-get (reader-session-preparations session) key)))
    (when (current-module-source-observer)
      ((current-module-source-observer) 'publication-preparation-requests 1))
    (if previous
      (begin (reader-check-preparation-policy! session previous) (reader-derived-input session previous source))
      (let (value
             (begin
               (when (current-module-source-observer)
                 ((current-module-source-observer) 'publication-policy-checks 1))
               (yuanxu-prepare-module-publication source capture: (cut reader-capture-input session <...>))))
        (when (current-module-source-observer)
          ((current-module-source-observer) 'publication-preparation-walks 1))
        (hash-put! (reader-session-preparations session) key value)
        (set! (reader-session-publication-prepared-count session) (+ (reader-session-publication-prepared-count session) 1))
        (reader-add-input-guard! session value)
        value))))
(def (reader-check-preparation-policy! (session : reader-session) (prepared :~ object?))
  ;; Never cache authoring admission: MOP policy objects may change without
  ;; changing source bytes. Recheck the actual policy before using syntax.
  (let* ((source (.ref prepared 'source))
         (metadata (yuanxu-module-source-ref-metadata source))
         (owner (cdr (or (assq 'declaration-id metadata) (assq 'module-id metadata))))
         (root (cdr (or (assq 'module-root metadata) (assq 'module-tree-root metadata))))
         (policy yuanxu-default-module-style-policy))
    (when (current-module-source-observer)
      ((current-module-source-observer) 'publication-policy-checks 1))
    ((.ref policy 'validate) policy owner root module-source-read)
    ;; A policy is an author-code boundary, not a source-cache window.
    ((.ref prepared 'admit-current))))
(def (reader-prepare-public-dependency (session : reader-session) (path : :string))
  ;; The SAME preparation owns source bytes and its original public binding.
  ;; On a hit run that original checker; do not recapture a changed ambient
  ;; name as a new successful identity. Compiler association remains scoped.
  (def key (list 'public-source path))
  (def previous (hash-get (reader-session-preparations session) key))
  (when (current-module-source-observer)
    ((current-module-source-observer) 'public-preparation-requests 1))
  (if previous
    (begin
      ((source-preparation-invoke previous))
      (reader-enroll-candidate! session previous)
      (source-preparation-value previous))
    (let* ((binding #f)
           (input (public-dependency-input path
                    capture: (cut reader-capture-input session <...>) bind: (lambda (value) (set! binding value)))))
      (when input
        (let (origin (reader-add-input-guard! session input path))
          (set! (source-preparation-invoke origin)
            (lambda ()
              (public-dependency-input path input #t binding: binding
                bind: (lambda (current) (set! binding current)))))
          (hash-put! (reader-session-preparations session) key origin)
          (reader-enroll-candidate! session origin)
          (set! (reader-session-public-prepared-count session) (+ (reader-session-public-prepared-count session) 1)))
        (when (current-module-source-observer)
          ((current-module-source-observer) 'public-preparation-walks 1)))
      input)))
;; Project from the retained runtime graph into this publication's existing
;; input index. Do not retain a transitive context list for every root: on
;; overlapping/deep graphs those lists duplicate already-owned references.
;; Registration can grow, so resolve kernel-inputs afresh on EVERY visit.
(def (reader-for-each-kernel-context (compiler-contexts :~ hash-table?) context (visit : :procedure))
  (when (current-module-source-observer)
    ((current-module-source-observer) 'kernel-closure-requests 1)
    ((current-module-source-observer) 'kernel-closure-walks 1))
  (module-source-measure-operation 'reader-private-closure
   (lambda () (for-each-build-module context
    (lambda (child)
      (when (current-module-source-observer)
        ((current-module-source-observer) 'kernel-context-visits 1))
      ;; Canonical tools keep their complete separate source support.
      ;; Unknown contexts must still be traversed before filtering.
      (unless (captured-import-context? compiler-contexts child)
        (visit child)))
    (make-hash-table-eq)
    (lambda (child)
      (not (captured-import-context? compiler-contexts child)))))))
;; Capture only the existing native Context associations. Capturing the
;; session would also keep earlier sessions, preparation origins and the old
;; reader's publication guards alive across every refresh.
(def (reader-role-transfer (contexts :~ hash-table?) (inputs :~ hash-table?) (owners :~ hash-table?) (data :~ hash-table?) (initializers :~ hash-table?) (compiler-contexts :~ hash-table?) (native-contexts :~ hash-table?)) => :procedure
  (lambda (path owner-at available? install! tool? install-native!)
    (def native-rows '())
    (def context (transfer-role-context (hash-get contexts path)
      (cut reader-for-each-kernel-context compiler-contexts <...>)
      (lambda (child)
        (values (hash-get inputs child)
                (hash-get owners child)
                (or (hash-get data child) '())
                (hash-get initializers child)))
      owner-at
      (lambda (child)
        (or (tool? child)
            (let* ((row (hash-get native-contexts child))
                   (origin (and row (car row))))
              (and (registered-native-context-current? child origin)
                   (begin (set! native-rows (cons (cons child origin) native-rows)) #t)))))
      available? install!
      (lambda (reason)
        (when (current-module-source-observer)
          ((current-module-source-observer)
            (list 'reader-context-not-transferred path reason) 1)))
      (lambda ()
        (andmap (lambda (row) (registered-native-context-current? (car row) (cdr row)))
                native-rows))))
    (when context (for-each (lambda (row) (install-native! (car row) (cdr row))) native-rows))
    context))
