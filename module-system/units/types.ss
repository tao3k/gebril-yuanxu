;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; POO Record contracts for the V2 Units domain (Module, Feature, Role, Build).
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type Record String Symbol Bool List Any Or))
(export ModuleUnitRecord
        FeatureUnitRecord
        BuildScriptUnitRecord
        RoleUnitRecord)

(def ModuleUnitRecord
  (Record owner: [Symbol]
          identity: [(Or Symbol Bool)]
          module-root: [String]
          interface-path: [String]
          role-sources: [(List String)]
          declared-features: [(List Any)]
          declarative?: [Bool]))

(def FeatureUnitRecord
  (Record owner: [Symbol]
          feature-name: [Symbol]
          interface-path: [String]
          requires: [(List Symbol)]
          implied-modules: [(List Any)]
          declarative?: [Bool]))

(def BuildScriptUnitRecord
  (Record owner: [Symbol]
          path: [String]
          spec: [(List Any)]
          declarative?: [Bool]))

(def RoleUnitRecord
  (Record owner: [Symbol]
          role: [Symbol]
          path: [String]))
