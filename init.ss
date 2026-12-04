;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;; One selection epoch owns both windows. Mount names affect access paths;
;; requirements continue to use the original publication identities.
(yuanxu!
  ;; Core hosts Yuanxu's own engine unit suites directly under ./t alongside
  ;; its module qualification tree ./t/yanxu.
  :test-independent-dirs ("fixtures" "qualification")
  allow-root-independent-tests?: #t
  :load-modules "./modules" mode: explicit mount: Modules export: ModulesSource
  (json-schema)

  ;; Same module protocol, separate window. Library roots never own Scenarios.
  :load-modules "./scenarios" mode: explicit mount: Scenarios :test-dir "./t"
  :services
  (postgresql @ "./scenarios/gitea-postgresql/postgresql")
  (gitea @ "./scenarios/gitea-postgresql/gitea")
  :applications
  (gitea-postgresql @ "./scenarios/gitea-postgresql"))
