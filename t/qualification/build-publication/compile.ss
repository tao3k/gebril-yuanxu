;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Compile changed Core libraries with the installed, unmodified compiler.
(import (for-syntax
          (only-in :std/source this-source-file)
          (only-in "../../../module-system/building/source-package.ss" register-module-build-source!)))
(begin-syntax
  (register-module-build-source! (path-expand "../../.." (path-directory (this-source-file))) 'tao3k/yuanxu))

(import (only-in "../../../prelude.ss")
        :gerbil/compiler :gerbil/compiler/compile
        (only-in :std/crypto/digest sha256)
        (only-in :std/encoding/hex hex-encode)
        (only-in :std/misc/ports read-all-as-u8vector))
(def output (path-expand (getenv "CORE_BUILD_PUBLICATION_LIB")))
(def observations '())
(def (digest source) (hex-encode (sha256 (call-with-input-file source read-all-as-u8vector))))
(def baseline (getenv "CORE_BUILD_PUBLICATION_BASE" #f))
(def retained (make-hash-table))
(when baseline
  (call-with-input-file (path-expand "core-sources.sha256" baseline)
    (lambda (port)
      (let loop ()
        (let (row (read-line port))
          (unless (eof-object? row)
            (unless (and (>= (string-length row) 67)
                         (equal? (substring row 64 66) "  "))
              (error "invalid baseline source manifest"))
            (hash-put! retained (substring row 66 (string-length row)) (substring row 0 64))
            (loop)))))))
(for-each
  (lambda (source)
    (displayln "CORE-PUBLICATION-COMPILE " source)
    (force-output)
    (def before (digest source))
    (if (and baseline (equal? before (hash-get retained (path-expand source))))
      (displayln "CORE-PUBLICATION-REUSE " source)
      (begin
        (compile-module source
          [output-dir: output optimize: #t generate-ssxi: #t invoke-gsc: #t keep-scm: #t])
        (execute-pending-compile-jobs!)))
    (unless (equal? before (digest source)) (error "Core source changed during compilation" source))
    (set! observations (cons (cons (path-expand source) before) observations)))
  '("prelude.ss"
    ;; Compile the CURRENT macro/prelude closure into this owned overlay too.
    ;; Never pair an old installed prelude .ssi with new declaration exports.
    "module-system/building/source-closure.ss"
    "module-system/source/role-forms.ss"
    "module-system/bootstrap/body-inclusion.ss"
    "module-system/source/build-binding.ss"
    "module-system/source/module-prelude.ss"
    "module-system/source/config-prelude.ss"
    "module-system/source/role-preludes.ss"
    "module-system/authoring/import-policy.ss"
    "types/facts.ss"
    "modules/json-schema/json-schema-receipt.ss"
    "types/contracts.ss"
    "types/ports.ss"
    "admission/source.ss"
    "module-system/source/interface.ss"
    "module-system/source/preparation.ss"
    "module-system/source/admission.ss"
    "module-system/source/build.ss"
    "module-system/building/artifacts.ss"
    "ops/progress.ss"
    "ops/func.ss"
    "observability/testing-script.ss"
    "admission/publication.ss"
    "module-system/source/reader.ss"
    "module-system/building/build-projection.ss"
    "module-system/building/interface.ss"
    "module-system/selection/init-syntax.ss"))
(call-with-output-file (list path: (path-expand "core-sources.sha256" (path-directory output)) truncate: #t)
  (lambda (port)
    (for-each (lambda (row)
      (display (cdr row) port) (display "  " port) (display (car row) port) (newline port))
      (reverse observations))))
