;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; POO Prototypes and MOP Single/Multi-Dispatch for the V2 Units domain.
;;; Replaces central `(case kind ...)` switches with clean extensible MOP
;;; methods specialized on `(UnitPrototype x Mode)` and `(UnitPrototype x TargetKind)`.
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/mop .defgeneric .defmethod)
        (only-in :tao3k/yuanxu/module-system/epoch/objects
                 epoch-watch-file! epoch-watch-dir! epoch-watch-absent!)
        (only-in :tao3k/yuanxu/module-system/source/role-forms
                 module-build-role-kind module-build-static-spec)
        (only-in :tao3k/yuanxu/module-system/building/program-products make-target?)
        :tao3k/yuanxu/module-system/units/func)
(export Unit.
        ModuleUnit.
        FeatureUnit.
        BuildScriptUnit.
        RoleUnit.
        make-module-unit
        make-feature-unit
        make-build-script-unit
        make-role-unit
        unit-role-files
        unit-inspect
        unit-project)

;; ── POO Prototype Hierarchy (constant `:=` slots -> zero read-recording overhead) ──

(.def Unit.
  (owner := #f)
  (path := "")
  (root := ""))

(.def (RoleUnit. @ Unit.)
  (role := 'interface))

(.def (BuildScriptUnit. @ Unit.)
  (spec := #f)
  (ffi-targets := #f)
  (declarative? := #f))

(.def (FeatureUnit. @ Unit.)
  (feature-name := #f)
  (interface-path := "")
  (requires := '())
  (implied-modules := '())
  (declarative? := #f))

(.def (ModuleUnit. @ Unit.)
  (identity := #f)
  (module-root := "")
  (interface-path := "")
  (build-path := #f)
  (role-sources := '())
  (feature-dir := #f)
  (declared-features := '())
  (tags := '())
  (build-unit := #f)
  (declarative? := #f))

(def (make-role-unit owner role path)
  (.o (:: @ RoleUnit.)
      (owner := owner)
      (role := role)
      (path := path)
      (root := (path-directory path))))

(def (make-build-script-unit owner path (root (path-directory path)))
  (.o (:: @ BuildScriptUnit.)
      (owner := owner)
      (path := path)
      (root := root)))

(def (make-feature-unit owner feature-name interface-path)
  (.o (:: @ FeatureUnit.)
      (owner := owner)
      (feature-name := feature-name)
      (path := interface-path)
      (interface-path := interface-path)
      (root := (path-directory interface-path))))

(def (make-module-unit owner module-root interface-path)
  (.o (:: @ ModuleUnit.)
      (owner := owner)
      (path := interface-path)
      (root := module-root)
      (module-root := module-root)
      (interface-path := interface-path)))

;; ── MOP Single-Dispatch: owned role files ──

(.defgeneric unit-role-files (unit))

(.defmethod (unit-role-files (unit (prototype Unit.)))
  (list (.ref unit 'path)))

(.defmethod (unit-role-files (unit (prototype ModuleUnit.)))
  (let ((roles (.ref unit 'role-sources))
        (bp (.ref unit 'build-path)))
    (if bp (append roles (list bp)) roles)))

;; ── MOP Multi-Dispatch: `(unit-inspect unit mode epoch)` ──
;; Dispatches cleanly on `(UnitPrototype x Mode)` without central `case` switches.

(.defgeneric unit-inspect (unit mode epoch))

(.defmethod (unit-inspect (unit (prototype BuildScriptUnit.)) (mode (eql 'build-spec)) epoch)
  (let* ((path (.ref unit 'path))
         (_watch (epoch-watch-file! epoch path))
         (forms (read-source-datums-fast path))
         (kind (module-build-role-kind forms)))
    (if (not (eq? kind 'make-parameters))
      #f
      (let ((static (module-build-static-spec forms)))
        (if (and static (list? (car static)) (andmap make-target? (car static)))
          ;; Pure declarative build.ss: zero macro expansion, zero eval!
          (.o (:: @ BuildScriptUnit.)
              (owner := (.ref unit 'owner))
              (path := path)
              (root := (.ref unit 'root))
              (spec := (car static))
              (ffi-targets := (cdr static))
              (declarative? := #t))
          ;; Dynamic build.ss (e.g. computing cc/ld-options): only speculatively
          ;; evaluate referentially transparent scripts so side-effecting build.ss
          ;; never double-executes if the fast path later falls back to Layer 3.
          (and (pure-build-script-forms? forms)
               (with-catch (lambda (_) #f)
                 (lambda ()
                   (let-values (((spec ffi) (eval-isolated-build-script path)))
                     (and spec
                          (.o (:: @ BuildScriptUnit.)
                              (owner := (.ref unit 'owner))
                              (path := path)
                              (root := (.ref unit 'root))
                              (spec := spec)
                              (ffi-targets := ffi)
                              (declarative? := #f))))))))))))

(.defmethod (unit-inspect (unit (prototype FeatureUnit.)) (mode (eql 'build-spec)) epoch)
  (let* ((path (.ref unit 'interface-path))
         (dir (path-strip-trailing-directory-separator (path-directory path))))
    (and (epoch-watch-dir! epoch dir)
         (epoch-watch-file! epoch path)
         (let* ((forms (read-source-datums-fast path))
                (parsed (parse-declarative-feature-interface path forms)))
           (and parsed
                (.o (:: @ FeatureUnit.)
                    (owner := (.ref unit 'owner))
                    (feature-name := (.ref unit 'feature-name))
                    (path := path)
                    (interface-path := path)
                    (root := dir)
                    (requires := (.ref parsed 'requires))
                    (implied-modules := (.ref parsed 'implied-modules))
                    (declarative? := #t)))))))

(.defmethod (unit-inspect (unit (prototype ModuleUnit.)) (mode (eql 'build-spec)) epoch)
  (let* ((owner (.ref unit 'owner))
         (module-root (.ref unit 'module-root))
         (iface-path (.ref unit 'interface-path)))
    (let-values (((role-sources build-path feature-dir)
                  (discover-module-role-files module-root epoch)))
      (let* ((iface-forms (read-source-datums-fast iface-path))
             (parsed (parse-declarative-module-interface iface-path iface-forms)))
        (and parsed
             (let ((build-unit
                    (if build-path
                      (unit-inspect (make-build-script-unit owner build-path module-root)
                                    'build-spec epoch)
                      #f)))
               (and (or (not build-path) build-unit)
                    ;; Note: if `build.ss` declares ffi-targets, defer to full
                    ;; compilation path which owns `current-module-ffi-build`.
                    (or (not build-unit) (not (.ref build-unit 'ffi-targets)))
                    (.o (:: @ ModuleUnit.)
                        (owner := owner)
                        (path := iface-path)
                        (root := module-root)
                        (module-root := module-root)
                        (interface-path := iface-path)
                        (identity := (.ref parsed 'identity))
                        (tags := (.ref parsed 'tags))
                        (declared-features := (.ref parsed 'declared-features))
                        (role-sources := role-sources)
                        (build-path := build-path)
                        (feature-dir := feature-dir)
                        (build-unit := build-unit)
                        (declarative? := #t)))))))))

;; ── MOP Multi-Dispatch: `(unit-project unit target epoch)` ──
;; Extracts build target demands cleanly per unit prototype.

(.defgeneric unit-project (unit target epoch))

(.defmethod (unit-project (unit (prototype ModuleUnit.)) (target (eql 'std-make-spec)) _epoch)
  (let* ((bu (.ref unit 'build-unit))
         (spec (and bu (.ref bu 'spec))))
    (.o (owner := (.ref unit 'owner))
        (module-root := (.ref unit 'module-root))
        (role-sources := (.ref unit 'role-sources))
        (build-targets := (or spec '())))))

(.defmethod (unit-project (unit (prototype FeatureUnit.)) (target (eql 'std-make-spec)) _epoch)
  (.o (owner := (.ref unit 'owner))
      (feature-name := (.ref unit 'feature-name))
      (interface-path := (.ref unit 'interface-path))))

(.defmethod (unit-project (unit (prototype BuildScriptUnit.)) (target (eql 'std-make-spec)) _epoch)
  (.o (owner := (.ref unit 'owner))
      (path := (.ref unit 'path))
      (build-targets := (or (.ref unit 'spec) '()))))
