;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; POO Record contracts for the V2 Source Epoch domain.
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/type Record String Symbol Bool Any List Or))
(export SourceStampRecord
        SourceUnitRecord
        BuildSpecCacheRecord)

(def SourceStampRecord
  (Record path: [String]
          kind: [Symbol]))

(def SourceUnitRecord
  (Record path: [String]
          identity: [(Or Symbol Bool)]
          header-free?: [Bool]
          deps: [(List Any)]
          unknown-heads: [(List Any)]
          local-import-macro?: [Bool]
          dynamic-import?: [Bool]
          reexports-imports?: [Bool]))

(def BuildSpecCacheRecord
  (Record spec: [(List Any)]
          identities: [(List Any)]
          foreign?: [Bool]))
