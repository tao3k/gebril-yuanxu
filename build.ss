#!/usr/bin/env gxi
;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import (only-in :std/source this-source-file)
        (only-in :std/build-script defbuild-script)
        (only-in :clan/poo/object .call)
        (only-in "./core-spec.ss" core-spec)
        (only-in "./init.ss" tao3k/yuanxu.init.exports))

;; Install Core libraries and the built-in `json-schema` (`json-proto`) module.
(defbuild-script
  (append core-spec
          (.call tao3k/yuanxu.init.exports .make-spec-for '(Modules/json-schema))))
