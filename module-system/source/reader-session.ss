;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; One reader's source associations and generation-local counters.
(import (only-in :tao3k/yuanxu/module-system/source/import-provenance module-import-provenance
                 registered-native-context-origin captured-import-context?)
        (only-in :tao3k/yuanxu/module-system/building/source-closure for-each-build-module)
        (only-in :tao3k/yuanxu/module-system/source/reader-support source-observation-rows))
(export (struct-out reader-session) (struct-out candidate-support) new-reader-session
        reader-session-guards reader-session-guard-count reader-session-add-guard!
        reader-session-admit-native-context!)

;; One unpublished operation's support, released after its recording frame.
(defstruct candidate-support (guards tools tool-rows open? epoch-current metadata-current directory-location?) final: #t)

(defstruct reader-session
  (guard-support dependencies refused? evaluated-interface-bindings
   input-origins kernel-contexts kernel-inputs kernel-source-count kernel-progress-key kernel-owners kernel-data
   kernel-initializers preparations public-prepared-count publication-prepared-count
   candidate tool-contexts tool-paths tool-dependencies tool-observations compiler-contexts native-contexts
   interpreter-observations tool-rows previous-context check-current check-current/closed open-boundary)
  final: #t)

(def (reader-session-guards (session : reader-session))
  (car (reader-session-guard-support session)))
(def (reader-session-guard-count (session : reader-session))
  (cdr (reader-session-guard-support session)))
(def (reader-session-add-guard! (session : reader-session) guard)
  ;; Publish the new guard spine and its exact diagnostic width together.
  (let (support (reader-session-guard-support session))
    (set! (reader-session-guard-support session)
      (cons (cons guard (car support)) (1+ (cdr support))))))

(def (new-reader-session previous-context) => reader-session
  (def dependencies (make-hash-table))
  (def kernel-contexts (make-hash-table))
  (def kernel-inputs (make-hash-table-eq))
  (def kernel-owners (make-hash-table-eq))
  (def kernel-data (make-hash-table-eq))
  (def kernel-initializers (make-hash-table-eq))
  (def preparations (make-hash-table))
  (def candidate (make-parameter #f))
  (defvalues (tool-contexts tool-paths tool-dependencies tool-observations compiler-contexts)
    (module-import-provenance))
  (make-reader-session (cons '() 0) dependencies #f 0
    (make-hash-table-eq) kernel-contexts kernel-inputs 0 (gensym 'reader-compiled-imports)
    kernel-owners kernel-data kernel-initializers
    preparations 0 0 candidate
    tool-contexts tool-paths tool-dependencies tool-observations compiler-contexts (make-hash-table-eq)
    (hash->list tool-observations) (source-observation-rows tool-observations) previous-context #f #f #f))

;; Compiled imports retain their native Gerbil dependency closure. Keep exact
;; observed origins separate from the bootstrap compiler capability catalog.
(def (reader-session-admit-native-context! (session : reader-session) context)
  (def origins (reader-session-native-contexts session))
  (def tools (reader-session-compiler-contexts session))
  (def (known? child) => :boolean
    (if (or (hash-key? origins child) (captured-import-context? tools child)) #t #f))
  (unless (known? context)
    (for-each-build-module context
      (lambda (child)
        (unless (known? child)
          (let (origin (registered-native-context-origin child))
            (when origin (hash-put! origins child (cons origin #f))))))
      (make-hash-table-eq)
      (lambda (child) (not (known? child))))))
