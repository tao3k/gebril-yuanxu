;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import "types.ss"
        (for-template "./json-schema-source.ss")
        (only-in :tao3k/yuanxu/module-system/source/module-binding module-binding-action)
        (only-in :tao3k/yuanxu/module-system/source/compiled-role
                 bind-deferred-interfaces deferred-interface-values)
        (only-in "json-schema-normalize.ss" yuanxu-json-schema-normalize)
        (only-in "json-schema-receipt.ss" yuanxu-json-schema->contract-artifact yuanxu-json-schema-contract-artifact?)
        (only-in "json-schema-validate.ss" yuanxu-json-schema-contract-artifact-validate)
        (only-in "json-schema-contract.ss" yuanxu-json-schema->contract)
        (only-in "json-proto.ss"
                 json-proto json-proto/static json-proto-at json-proto-file json-proto-datum
                 json-proto-text json-proto-decode json-proto-schema
                 compile-json-proto-plan json-proto-plan? reset-json-proto-plan-cache!
                 record-defaults record-extend proto-compose proto->json-hash
                 record->json-schema))
(export read-schema normalize-schema compile-schema schema-contract validate-schema
        json-proto json-proto/static json-proto-at json-proto-file json-proto-datum
        json-proto-text json-proto-decode json-proto-schema
        compile-json-proto-plan json-proto-plan? reset-json-proto-plan-cache!
        record-defaults record-extend proto-compose proto->json-hash
        record->json-schema)
(bind-deferred-interfaces "./json-schema-source.ss")

(def schema-reader
  (.o source-reader: (deferred-interface-values
                       "./json-schema-source.ss"
                       tao3k/yuanxu/modules/json-schema/json-schema-source
                       (yuanxu-json-schema-read-file) module-binding-action)))

(def (read-schema (path : :string))
  ((.get schema-reader source-reader yuanxu-json-schema-read-file) path))
(def (normalize-schema (source :~ schema-source?))
  (yuanxu-json-schema-normalize source))
(def (compile-schema (source :~ schema-source?))
  (yuanxu-json-schema->contract-artifact source))
(def (schema-contract (identity : :symbol) (source :~ schema-source?))
  (yuanxu-json-schema->contract identity source))
(def (validate-schema (artifact :~ yuanxu-json-schema-contract-artifact?) candidate)
  (yuanxu-json-schema-contract-artifact-validate artifact candidate))
