;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;;
;;; POO Prototypes and MOP single-dispatch generics for the V2 Source Epoch:
;;;   - SourceStamp. hierarchy (`FileStamp.`, `DirStamp.`, `AbsentStamp.`)
;;;   - SourceUnit. & SourceEpoch.
;;;   - EpochStore. dual-backend (`PortableEpochStore.` zero-dependency hot path
;;;     + runtime-detected `StdCasEpochStore.` adapter reusing `:std/make/cas`
;;;     when active in the host Gerbil runtime without breaking CI toolchains).
(import (runtime: :clan/poo/object)
        (only-in :clan/poo/mop .defgeneric .defmethod)
        (only-in :gerbil/expander import-module __module-registry)
        :tao3k/yuanxu/module-system/epoch/cache)
(export SourceStamp.
        FileStamp.
        DirStamp.
        AbsentStamp.
        SourceUnit.
        SourceEpoch.
        EpochStore.
        PortableEpochStore.
        StdCasEpochStore.
        make-file-stamp
        make-dir-stamp
        make-absent-stamp
        make-source-unit
        make-source-epoch
        make-portable-epoch-store
        make-std-cas-epoch-store
        select-epoch-store
        stamp-current?
        stamp->raw
        epoch-store-read
        epoch-store-write!
        epoch-store-gc!
        epoch-watch-file!
        epoch-watch-dir!
        epoch-watch-absent!
        epoch-stamps-vector)

;; ── SourceStamp. POO Prototype Hierarchy + MOP Single-Dispatch ──

(.def SourceStamp.
  (path := "")
  (kind := 'absent)
  (raw := #f))

(.def (FileStamp. @ SourceStamp.)
  (kind := 'regular)
  (size := 0)
  (expected-bytes := #f))

(.def (DirStamp. @ SourceStamp.)
  (kind := 'directory))

(.def (AbsentStamp. @ SourceStamp.)
  (kind := 'absent))

(.defgeneric stamp-current? (stamp now))
(.defgeneric stamp->raw (stamp))

(.defmethod (stamp->raw (stamp (prototype SourceStamp.)))
  (.ref stamp 'raw))

(.defmethod (stamp-current? (stamp (prototype SourceStamp.)) now)
  (let ((raw (.ref stamp 'raw)))
    (and raw (raw-stamp-current? raw now))))

(.defmethod (stamp-current? (stamp (prototype FileStamp.)) now)
  (let ((raw (.ref stamp 'raw)))
    (cond
     ((and raw (raw-stamp-current? raw now)) #t)
     ((and raw (u8vector? (.ref stamp 'expected-bytes)))
      (eq? #t (verify-file-bytes-exact (.ref stamp 'path) (.ref stamp 'expected-bytes))))
     (else #f))))

(def (make-file-stamp (path : :string) (expected-bytes #f))
  (let ((raw (capture-raw-file-stamp path)))
    (and raw
         (.o (:: @ FileStamp.)
             (path := path)
             (kind := 'regular)
             (size := (vector-ref raw 4))
             (raw := raw)
             (expected-bytes := expected-bytes)))))

(def (make-dir-stamp (path : :string))
  (let ((raw (capture-raw-dir-stamp path)))
    (and raw
         (.o (:: @ DirStamp.)
             (path := path)
             (kind := 'directory)
             (raw := raw)))))

(def (make-absent-stamp (path : :string))
  (.o (:: @ AbsentStamp.)
      (path := path)
      (kind := 'absent)
      (raw := (capture-raw-absent-stamp path))))

;; ── EpochStore. POO Prototype Hierarchy + MOP Single-Dispatch ──
;; Supports both zero-dependency `PortableEpochStore.` (11ms warm path, works on
;; all Gerbil versions including CI 2591dcd) and `StdCasEpochStore.` (dynamically
;; binds `:std/make/cas/store` when already loaded or explicitly enabled, sharing
;; `<GERBIL_PATH>/cas`, LRU auto-GC, lease safety, and HTTP remote CAS).

(.def EpochStore.
  (backend := 'portable)
  (root := ""))

(.def (PortableEpochStore. @ EpochStore.)
  (backend := 'portable))

(.def (StdCasEpochStore. @ EpochStore.)
  (backend := 'std-cas)
  (cas-store := #f)
  (ops := #f))

(.defgeneric epoch-store-read (store namespace key))
(.defgeneric epoch-store-write! (store namespace key datum))
(.defgeneric epoch-store-gc! (store))

(def (portable-store-path store namespace key)
  (let* ((ns (if (symbol? namespace) (symbol->string namespace) namespace))
         (hash (fnv1a-64-hex (object->string (list +epoch-schema-version+ ns key)))))
    (path-expand (string-append ns "/" hash ".sexp") (.ref store 'root))))

(.defmethod (epoch-store-read (store (prototype PortableEpochStore.)) namespace key)
  (let ((p (portable-store-path store namespace key)))
    (with-catch (lambda (_) #f)
      (lambda () (and (file-exists? p) (call-with-input-file p read))))))

(.defmethod (epoch-store-write! (store (prototype PortableEpochStore.)) namespace key datum)
  (atomic-write-datum! (portable-store-path store namespace key) datum))

(.defmethod (epoch-store-gc! (store (prototype PortableEpochStore.)))
  (void))

;; Runtime-only bridge into `:std/make/cas/store` (zero compile-time import).
(def +std-cas-ops+ #f)
(def +std-cas-probed?+ #f)

(def (std-cas-module-loaded?) => :boolean
  (if (or (hash-get __module-registry 'std/make/cas/store)
          (hash-get __module-registry ':std/make/cas/store))
    #t #f))

(def (resolve-std-cas-ops (allow-load? : :boolean := #f))
  (cond
   (+std-cas-ops+ +std-cas-ops+)
   ((and (not allow-load?) (not (std-cas-module-loaded?))) #f)
   ((and +std-cas-probed?+ (not allow-load?)) #f)
   (else
    (set! +std-cas-probed?+ #t)
    (with-catch (lambda (_) #f)
      (lambda ()
        (when allow-load?
          (import-module ':std/make/cas/store #f #t)
          (import-module ':std/encoding/hex #f #t))
        (let ((open-fn     (eval 'std/make/cas/store#open-cas-store))
              (lookup-fn   (eval 'std/make/cas/store#cas-lookup-manifest))
              (publish-fn  (eval 'std/make/cas/store#cas-publish-manifest!))
              (outputs-fn  (eval 'std/make/cas/store#CasManifest-outputs))
              (bytes-fn    (eval 'std/make/cas/store#cas-entry-bytes))
              (sha256-fn   (eval 'std/make/cas/store#cas-sha256-bytes))
              (gc-fn       (eval 'std/make/cas/store#cas-maybe-auto-gc!))
              (root-fn     (eval 'std/make/cas/store#cas-store-root))
              (hex-fn      (eval 'std/encoding/hex#hex-encode)))
          (let ((ops (.o (open := open-fn)
                         (lookup := lookup-fn)
                         (publish := publish-fn)
                         (outputs := outputs-fn)
                         (entry-bytes := bytes-fn)
                         (sha256 := sha256-fn)
                         (gc := gc-fn)
                         (store-root := root-fn)
                         (hex := hex-fn))))
            (set! +std-cas-ops+ ops)
            ops)))))))

(def (std-cas-action-key ops namespace key)
  (let* ((s (object->string (list 'yuanxu-epoch-cas +epoch-schema-version+ namespace key)))
         (dig ((.ref ops 'sha256) (string->utf8 s))))
    ((.ref ops 'hex) dig)))

(.defmethod (epoch-store-read (store (prototype StdCasEpochStore.)) namespace key)
  (with-catch (lambda (_) #f)
    (lambda ()
      (let* ((ops (.ref store 'ops))
             (cas (.ref store 'cas-store))
             (akey (std-cas-action-key ops namespace key))
             (man ((.ref ops 'lookup) cas akey)))
        (and man
             (let ((outs ((.ref ops 'outputs) man)))
               (and (pair? outs)
                    (let ((bv ((.ref ops 'entry-bytes) cas (car outs))))
                      (and (u8vector? bv)
                           (call-with-input-string (utf8->string bv) read))))))))))

(.defmethod (epoch-store-write! (store (prototype StdCasEpochStore.)) namespace key datum)
  (with-catch (lambda (_) #f)
    (lambda ()
      (let* ((ops (.ref store 'ops))
             (cas (.ref store 'cas-store))
             (akey (std-cas-action-key ops namespace key))
             (bv (string->utf8 (call-with-output-string (lambda (p) (write datum p))))))
        ((.ref ops 'publish) cas akey (list (cons "payload.sexp" bv)))
        #t))))

(.defmethod (epoch-store-gc! (store (prototype StdCasEpochStore.)))
  (with-catch (lambda (_) (void))
    (lambda ()
      (let ((ops (.ref store 'ops))
            (cas (.ref store 'cas-store)))
        ((.ref ops 'gc) cas)
        (void)))))

(def (make-portable-epoch-store (root (epoch-cache-root)))
  (.o (:: @ PortableEpochStore.)
      (backend := 'portable)
      (root := root)))

(def (make-std-cas-epoch-store (cas-dir #f) allow-load?: (allow-load? #f))
  (let ((ops (resolve-std-cas-ops allow-load?)))
    (and ops
         (with-catch (lambda (_) #f)
           (lambda ()
             (let ((cas ((.ref ops 'open) cas-dir)))
               (.o (:: @ StdCasEpochStore.)
                   (backend := 'std-cas)
                   (root := ((.ref ops 'store-root) cas))
                   (cas-store := cas)
                   (ops := ops))))))))

(def (select-epoch-store)
  (let* ((flag (getenv "YUANXU_EPOCH_USE_STD_CAS" "auto"))
         (force-cas? (or (string=? flag "1") (string=? flag "true")))
         (disable-cas? (or (string=? flag "0") (string=? flag "false"))))
    (or (and (not disable-cas?)
             (or force-cas? (std-cas-module-loaded?))
             (make-std-cas-epoch-store #f allow-load?: force-cas?))
        (make-portable-epoch-store))))

;; ── SourceUnit. & SourceEpoch. POO Prototypes ──

(.def SourceUnit.
  (path := "")
  (text := #f)
  (raw-prelude := #f)
  (resolved-prelude := #f)
  (identity := #f)
  (namespace := #f)
  (header-free? := #t)
  (deps := '())
  (unknown-heads := '())
  (local-import-macro? := #f)
  (dynamic-import? := #f)
  (reexports-imports? := #f)
  (stamp := #f))

(def (make-source-unit path text raw-prelude resolved-prelude identity namespace
                       header-free? deps unknown-heads local-import-macro?
                       dynamic-import? reexports-imports? (stamp #f))
  (.o (:: @ SourceUnit.)
      (path := path)
      (text := text)
      (raw-prelude := raw-prelude)
      (resolved-prelude := resolved-prelude)
      (identity := identity)
      (namespace := namespace)
      (header-free? := header-free?)
      (deps := deps)
      (unknown-heads := unknown-heads)
      (local-import-macro? := local-import-macro?)
      (dynamic-import? := dynamic-import?)
      (reexports-imports? := reexports-imports?)
      (stamp := stamp)))

(.def SourceEpoch.
  (now := 0.0)
  (store := #f)
  (file-stamps := #f)
  (dir-stamps := #f)
  (absent-stamps := #f)
  (unit-indices := #f)
  (dirty-indices := #f))

(def (make-source-epoch (store #f))
  (.o (:: @ SourceEpoch.)
      (now := (epoch-now-seconds))
      (store := (or store (select-epoch-store)))
      (file-stamps := (make-hash-table))
      (dir-stamps := (make-hash-table))
      (absent-stamps := (make-hash-table))
      (unit-indices := (make-hash-table))
      (dirty-indices := (make-hash-table))))

(def (epoch-watch-file! (epoch :~ object?) (path : :string) (raw-stamp #f))
  (let ((tbl (.ref epoch 'file-stamps)))
    (or (hash-get tbl path)
        (let ((st (or raw-stamp (capture-raw-file-stamp path))))
          (when st (hash-put! tbl path st))
          st))))

(def (epoch-watch-dir! (epoch :~ object?) (path : :string))
  (let ((tbl (.ref epoch 'dir-stamps)))
    (or (hash-get tbl path)
        (let ((st (capture-raw-dir-stamp path)))
          (when st (hash-put! tbl path st))
          st))))

(def (epoch-watch-absent! (epoch :~ object?) (path : :string))
  (let ((tbl (.ref epoch 'absent-stamps)))
    (or (hash-get tbl path)
        (let ((st (capture-raw-absent-stamp path)))
          (hash-put! tbl path st)
          st))))

(def (epoch-stamps-vector (epoch :~ object?)) => :vector
  (let ((rows '()))
    (hash-for-each (lambda (_k v) (set! rows (cons v rows))) (.ref epoch 'dir-stamps))
    (hash-for-each (lambda (_k v) (set! rows (cons v rows))) (.ref epoch 'file-stamps))
    (hash-for-each (lambda (_k v) (set! rows (cons v rows))) (.ref epoch 'absent-stamps))
    (list->vector rows)))
