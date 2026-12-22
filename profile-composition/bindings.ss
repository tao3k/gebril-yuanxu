;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Inert Profile selection and lexical binding values used by composition.

(import (runtime: :clan/poo/object))

(export yuanxu-module-scope
        yuanxu-profile-ref
        yuanxu-scenario-module-binding
        yuanxu-scenario-profile-binding)

;; A bounded declaration binds an existing runtime scope, without copying it,
;; forcing publication/source slots, or manufacturing source admission evidence.
(def (yuanxu-module-scope value)
  (unless (object? value)
    (error "use-module bounded body requires a POO scope" value))
  value)

(def (yuanxu-profile-ref (module :~ object?) (slot : :symbol))
  (.ref module slot))

(def (yuanxu-scenario-module-binding (alias : :symbol) (module :~ object?))
  (let ((alias-value alias)
        (module-value module))
    (.o (kind 'yuanxu.scenario.module-binding.v1)
        (alias alias-value)
        (module module-value))))

(def (yuanxu-scenario-profile-binding (alias : :symbol) (slot : :symbol))
  (let ((alias-value alias)
        (slot-value slot))
    (.o (kind 'yuanxu.scenario.profile-binding.v1)
        (alias alias-value)
        (slot slot-value))))
