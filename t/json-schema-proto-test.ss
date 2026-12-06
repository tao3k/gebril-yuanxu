;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
(import (only-in :clan/poo/type Record MonomorphicObject String Symbol List validate)
        (only-in :clan/poo/number Integer)
        (only-in :clan/poo/object .o .@ .ref .slot? .all-slots)
        (only-in :std/io/tempfile make-temporary-file-name)
        (only-in :std/test test-suite check-equal? check-exception)
        (only-in :tao3k/yuanxu/observability/testing-case yuanxu-test-case)
        (only-in :tao3k/yuanxu/modules/json-schema/json-proto
                 json-proto json-proto-text))
(export json-schema-proto-test)

;; A small Contract in the standard shape: typed Record fields, a nested
;; Record, and a name-keyed collection of Records.
(def Resource
  (Record cpu: (list Integer)
          memory: (list String)
          mode: (list Symbol)))
(def Profile
  (Record kind: (list Symbol)
          capabilities: (list (List Symbol))
          resource: (list Resource)
          tier: (list Symbol default: 'standard)
          extra: (list Resource optional: #t)))
(def Config
  (Record title: (list String)
          profiles: (list (MonomorphicObject Profile))))

(def Defaults
  (.o title: "defaults"
      profiles: (.o a: (.o kind: 'nono capabilities: '(run read) tier: 'standard
                           resource: (.o cpu: 1 memory: "1Gi" mode: 'ro)))))

(def (string-contains text fragment)
  (let ((n (string-length text)) (m (string-length fragment)))
    (let loop ((i 0))
      (cond ((> (+ i m) n) #f)
            ((string=? (substring text i (+ i m)) fragment) i)
            (else (loop (+ i 1)))))))

(def (refused-with? fragments thunk)
  (try (thunk) #f
       (catch (e)
         (let (text (string-append (error-message e) " "
                                   (call-with-output-string (lambda (p) (write (error-irritants e) p)))))
           (and (every (lambda (fragment) (string-contains text fragment)) fragments) #t)))))

(def (final . layers) (.o (:: @ (append layers (list Defaults)))))
(def (cpu-of config profile) (.@ (resource-of config profile) cpu))
(def (resource-of config profile) (.@ (.ref (.@ config profiles) profile) resource))

(def (with-json-file text test)
  (let (path (make-temporary-file-name "json-proto-"))
    (dynamic-wind
     (lambda () (call-with-output-file (list path: path truncate: #t) (lambda (p) (display text p))))
     (lambda () (test path))
     (lambda () (delete-file path)))))

(def json-schema-proto-test
  (test-suite "Core json-proto decodes JSON layers into partial prototypes"
    (yuanxu-test-case "an absent key inherits and a leaf key replaces"
      (let (layer (json-proto-text Config "{\"title\": \"ci\"}"))
        (check-equal? (.@ (final layer) title) "ci")
        (check-equal? (cpu-of (final layer) 'a) 1)))
    (yuanxu-test-case "a nested Record is refined and keeps its siblings"
      (let (layer (json-proto-text Config
                    "{\"profiles\": {\"a\": {\"resource\": {\"cpu\": 4}}}}"))
        (check-equal? (cpu-of (final layer) 'a) 4)
        (check-equal? (.@ (resource-of (final layer) 'a) memory) "1Gi")
        (check-equal? (.@ (.@ (.@ (final layer) profiles) a) kind) 'nono)))
    (yuanxu-test-case "a typed Symbol and a typed list decode through their Types"
      (let (layer (json-proto-text Config
                    "{\"profiles\": {\"a\": {\"kind\": \"cube\", \"capabilities\": [\"write\"]}}}"))
        (check-equal? (.@ (.@ (.@ (final layer) profiles) a) kind) 'cube)
        ;; A list replaces the inherited list; JSON never appends.
        (check-equal? (.@ (.@ (.@ (final layer) profiles) a) capabilities) '(write))))
    (yuanxu-test-case "a new map entry starts from its Type and an old entry survives"
      (let (layer (json-proto-text Config
                    "{\"profiles\": {\"b\": {\"kind\": \"cube\", \"capabilities\": [], \"resource\": {\"cpu\": 8, \"memory\": \"2Gi\", \"mode\": \"rw\"}}}}"))
        (check-equal? (cpu-of (final layer) 'b) 8)
        (check-equal? (cpu-of (final layer) 'a) 1)
        (check-equal? (.@ (.@ (.@ (final layer) profiles) b) kind) 'cube)
        ;; A declared default applies to a new entry; an absent optional Record
        ;; stays absent instead of becoming an empty object.
        (check-equal? (.@ (.@ (.@ (final layer) profiles) b) tier) 'standard)
        (check-equal? (.slot? (.ref (.@ (final layer) profiles) 'b) 'extra) #f)))
    (yuanxu-test-case "the left parent wins across two JSON layers"
      (let ((ci (json-proto-text Config "{\"profiles\": {\"a\": {\"resource\": {\"cpu\": 9}}}}"))
            (base (json-proto-text Config
                    "{\"profiles\": {\"a\": {\"resource\": {\"cpu\": 2, \"memory\": \"4Gi\"}}}}")))
        (check-equal? (cpu-of (final ci base) 'a) 9)
        (check-equal? (.@ (resource-of (final ci base) 'a) memory) "4Gi")
        (check-equal? (cpu-of (final base ci) 'a) 2)))
    (yuanxu-test-case "a composed value is admitted once by the Contract"
      (let (layer (json-proto-text Config "{\"title\": \"ci\"}"))
        (check-equal? (.@ (validate Config (final layer)) title) "ci")))
    (yuanxu-test-case "an unknown key is refused with its JSON Pointer"
      (check-equal?
       (refused-with? '("unknown slot" "/profiles/a/resource/cpus" "cpus")
         (lambda ()
           (json-proto-text Config
             "{\"profiles\": {\"a\": {\"resource\": {\"cpus\": 4}}}}" source: "test.json")))
       #t)
      (check-equal?
       (refused-with? '("test.json")
         (lambda () (json-proto-text Config "{\"nope\": 1}" source: "test.json")))
       #t))
    (yuanxu-test-case "a Type mismatch is refused with Type, slot and Pointer"
      (check-equal?
       (refused-with? '("does not satisfy" "/title" "title" "String")
         (lambda () (json-proto-text Config "{\"title\": 3}")))
       #t)
      (check-equal?
       (refused-with? '("expected a JSON object" "/profiles/a")
         (lambda () (json-proto-text Config "{\"profiles\": {\"a\": 7}}")))
       #t))
    (yuanxu-test-case "invalid JSON text names its source"
      (check-equal?
       (refused-with? '("invalid JSON" "bad.json")
         (lambda () (json-proto-text Config "{" source: "bad.json")))
       #t))
    (yuanxu-test-case "a constant slot cannot be set from data"
      (let (Fixed (Record id: (list Symbol constant: 'fixed) note: (list String)))
        (check-equal?
         (refused-with? '("constant" "/id")
           (lambda () (json-proto-text Fixed "{\"id\": \"other\"}")))
         #t)))
    (yuanxu-test-case "json-proto reads a file and every call reads current bytes"
      (with-json-file "{\"title\": \"one\"}"
        (lambda (path)
          (check-equal? (.@ (final (json-proto Config path)) title) "one")
          (call-with-output-file (list path: path truncate: #t)
            (lambda (p) (display "{\"title\": \"two\"}" p)))
          (check-equal? (.@ (final (json-proto Config path)) title) "two"))))
    (yuanxu-test-case "a relative path resolves against the file that contains the form"
      ;; No path-expand and no this-source-file: the macro captures the directory.
      (let (layer (json-proto Config "./fixtures/json-proto/ci.json"))
        (check-equal? (cpu-of (final layer) 'a) 6)
        (check-equal? (.@ (resource-of (final layer) 'a) memory) "1Gi")))
    (yuanxu-test-case "a missing file is refused"
      (check-exception (json-proto Config "/nonexistent/json-proto-missing.json") error?))))
