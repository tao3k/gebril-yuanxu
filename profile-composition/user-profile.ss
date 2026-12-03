;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: user profile objects and default config projection.
;;; Invariant: profile objects are declarative and do not realize descriptors.

(import (runtime: :clan/poo/object)
        :tao3k/yuanxu/module-system/selection/objects)

(export yuanxu-user-profile-kind
        yuanxu-user-profile-set-kind
        yuanxu-user-profile-diagnostic-kind
        yuanxu-user-profile-presentation-kind
        yuanxu-user-profile-set-presentation-kind
        yuanxu-user-profile-policy-receipt-kind
        yuanxu-user-profile-set-policy-receipt-kind
        yuanxuUserProfile
        yuanxuUserProfileSet
        yuanxuUserProfileExtend
        yuanxuDefaultUserSettings
        yuanxu-default-user-setting-keys
        yuanxuUserConfigFromProfile
        yuanxu-user-profile?
        yuanxu-user-profile-set?
        yuanxu-user-profile-name
        yuanxu-user-profile-set-name
        yuanxu-user-profile-set-default-profile-name
        yuanxu-user-profile-set-profiles
        yuanxu-user-profile-set-profile-names
        yuanxu-user-profile-set-find-profile
        yuanxu-user-profile-set-default-profile
        yuanxu-user-profile-module-bundles
        yuanxu-user-profile-modules
        yuanxu-user-profile-settings
        yuanxu-user-profile-setting-keys
        yuanxu-user-profile-object-kind?
        yuanxu-user-profile-alist-ref)

;;; User profiles group Doom-style module bundles and settings without crossing
;;; into descriptor realization or runtime activation.
;; : (-> Unit YuanxuUserProfileKind)
(def yuanxu-user-profile-kind
  "yuanxu.modules.user-profile.v1")

;;; Profile sets model Doom's profile registry as declarative data.
;; : (-> Unit YuanxuUserProfileSetKind)
(def yuanxu-user-profile-set-kind
  "yuanxu.modules.user-profile-set.v1")

;;; Profile diagnostics are user-facing doctor facts for profile declarations.
;; : (-> Unit YuanxuUserProfileDiagnosticKind)
(def yuanxu-user-profile-diagnostic-kind
  "yuanxu.modules.user-profile.diagnostic.v1")

;;; Profile presentation ids expose the higher-level user entrypoint shape.
;; : (-> Unit YuanxuUserProfilePresentationKind)
(def yuanxu-user-profile-presentation-kind
  "yuanxu.modules.user-profile.presentation.v1")

;;; Profile set presentations expose selection state without loading profiles.
;; : (-> Unit YuanxuUserProfileSetPresentationKind)
(def yuanxu-user-profile-set-presentation-kind
  "yuanxu.modules.user-profile-set.presentation.v1")

;;; Test-time profile policy receipts are not activation receipts.
;; : (-> Unit YuanxuUserProfilePolicyReceiptKind)
(def yuanxu-user-profile-policy-receipt-kind
  "yuanxu.modules.user-profile.policy-receipt.v1")

;;; Profile-set policy receipts validate registries before selection.
;; : (-> Unit YuanxuUserProfileSetPolicyReceiptKind)
(def yuanxu-user-profile-set-policy-receipt-kind
  "yuanxu.modules.user-profile-set.policy-receipt.v1")

;;; Boundary: profile checks keep root user files independent of constructors.
(def (yuanxu-user-profile-object-kind? value (expected-kind : :string)) => :boolean
  (if (and (object? value)
           (equal? (.ref value 'kind) expected-kind))
    #t #f))

;;; Boundary: user profile alist ref is the policy-visible edge for module-
;;; system, core behavior, keeping validation, lookup, or projection
;;; responsibilities centralized for callers.
(def (yuanxu-user-profile-alist-ref (entries : :list) key default-value)
  (let (entry (assoc key entries))
    (if entry (cdr entry) default-value)))

;;; Boundary: a user profile is the Doom-style high-level entrypoint; it groups
;;; module bundles, settings, and public setting keys without realizing modules.
(def (yuanxuUserProfile (name : :symbol) (module-bundles : :list) (settings :~ object?) (setting-keys : :list))
  (.o kind: yuanxu-user-profile-kind
      profile-name: name
      profile-selection-bundles: module-bundles
      user-settings: settings
      public-setting-keys: setting-keys))

;;; Profile sets are the Agentic AI Lab analogue of Doom's profiles.el: a named
;;; registry, a default profile key, and profile objects. No package or runtime
;;; synchronization happens here.
(def (yuanxuUserProfileSet (set-name : :symbol) (default-name : :symbol) (profile-list : :list))
  (.o kind: yuanxu-user-profile-set-kind
      profile-set-name: set-name
      default-profile-name: default-name
      user-profiles: profile-list))

;;; Default user settings are upstream-owned so root init.ss can stay close to
;;; Doom's init.el: module activation only, no strategy projection details.
(def (yuanxuDefaultUserSettings (profile-name : :symbol))
  (yuanxu-settings
   surface: "yuanxu"
   profile: (symbol->string profile-name)
   flow-mode: 'funflow
   loop-strategy: 'governed
   sandbox-policy: 'module-gated
   sandbox-backends: '(nono cube docker)
   mode-lock: "stable"))

;; : [Symbol]
(def yuanxu-default-user-setting-keys
  '(surface
    profile
    flow-mode
    loop-strategy
    sandbox-policy
    sandbox-backends
    mode-lock))

;;; Profile projection is the only adapter from Doom-style profile data into
;;; the stable config object consumed by existing tests and tooling.
(def (yuanxuUserConfigFromProfile (profile :~ object?))
  (yuanxuUserConfig
   (yuanxu-user-profile-modules profile)
   (yuanxu-user-profile-settings profile)))

(def (yuanxu-user-profile? value) => :boolean
  (yuanxu-user-profile-object-kind? value yuanxu-user-profile-kind))

(def (yuanxu-user-profile-set? value) => :boolean
  (yuanxu-user-profile-object-kind? value yuanxu-user-profile-set-kind))

(def (yuanxu-user-profile-name (profile :~ object?))
  (.ref profile 'profile-name))

(def (yuanxu-user-profile-set-name (profile-set :~ object?))
  (.ref profile-set 'profile-set-name))

(def (yuanxu-user-profile-set-default-profile-name (profile-set :~ object?))
  (.ref profile-set 'default-profile-name))

(def (yuanxu-user-profile-set-profiles (profile-set :~ object?))
  (.ref profile-set 'user-profiles))

;;; Profile names are registry keys. They are stable user-facing selectors,
;;; matching Doom's profile name role without inheriting its env var machinery.
(def (yuanxu-user-profile-set-profile-names (profile-set :~ object?))
  (map yuanxu-user-profile-name
       (yuanxu-user-profile-set-profiles profile-set)))

;;; Profile lookup is pure data selection; missing profiles are reported by the
;;; policy path instead of triggering runtime loading.
(def (yuanxu-user-profile-set-find-profile/add profile-name profiles)
  (using ((profile-name : :symbol) (profiles :- :list))
    (cond
   ((null? profiles) #f)
   ((equal? profile-name (yuanxu-user-profile-name (car profiles))) (car profiles))
   (else
    (yuanxu-user-profile-set-find-profile/add profile-name (cdr profiles))))))

(def (yuanxu-user-profile-set-find-profile (profile-set :~ object?) (profile-name : :symbol))
  (yuanxu-user-profile-set-find-profile/add
   profile-name
   (yuanxu-user-profile-set-profiles profile-set)))

(def (yuanxu-user-profile-set-default-profile (profile-set :~ object?))
  (yuanxu-user-profile-set-find-profile
   profile-set
   (yuanxu-user-profile-set-default-profile-name profile-set)))

(def (yuanxu-user-profile-module-bundles (profile :~ object?))
  (.ref profile 'profile-selection-bundles))

(def (yuanxu-user-profile-modules (profile :~ object?))
  (yuanxu-user-module-bundles->modules
   (yuanxu-user-profile-module-bundles profile)))

(def (yuanxu-user-profile-settings (profile :~ object?))
  (.ref profile 'user-settings))

(def (yuanxu-user-profile-setting-keys (profile :~ object?))
  (.ref profile 'public-setting-keys))

;;; Profile extension is an upstream helper for user init surfaces. Downstream
;;; init.ss files can patch kernel module features or append custom modules
;;; without manually rebuilding config objects. The derived profile receives
;;; user defaults for its own name; kernel settings remain kernel-owned.
(def (yuanxuUserProfileExtend (profile-name : :symbol) (base-profile :~ object?) (extra-module-bundles : :list))
  (yuanxuUserProfile profile-name
                      (yuanxu-user-module-bundles-extend
                       (yuanxu-user-profile-module-bundles base-profile)
                       extra-module-bundles)
                      (yuanxuDefaultUserSettings profile-name)
                      yuanxu-default-user-setting-keys))
