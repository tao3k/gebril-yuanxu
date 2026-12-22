;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Read one publication through its confined native imports and delayed roles.
(import (only-in :std/list/list find)
        (only-in :tao3k/yuanxu/configuration/json current-configuration-input-observer)
        (only-in :tao3k/yuanxu/ops/progress execution-progress!)
        (only-in :std/io/tempfile make-temporary-file-name)
        (only-in :gerbil/expander current-expander-context make-top-context
                 current-expander-module-import eval-syntax eval-module expander-context-id module-context-path
                 module-context-code module-context?
                 current-expander-compile current-expander-eval expander-context-table syntax-e
                 current-expander-compiling? current-expander-phi current-expander-marks
                 current-expander-path current-import-expander-phi current-export-expander-phi
                 core-read-module/sexp core-resolve-module-path core-resolve-library-module-path
                 core-import-module __module-registry)
        (only-in :clan/poo/type validate)
        (only-in :tao3k/yuanxu/module-system/building/program-products
                 ModuleBuildContract module-build-ffi-targets resolve-make-target-inputs)
        (only-in :tao3k/yuanxu/module-system/building/products
                 build-output-directory require-build-interface! call-with-selected-output-lock)
        (only-in :clan/poo/object/read-route require-read-route!)
        (only-in :clan/poo/object .o .+ .ref .slot? object?)
        (only-in :tao3k/yuanxu/module-system/source/collection
                 yuanxu-module-source-collection-optional-entrypoint)
        (only-in :tao3k/yuanxu/module-system/source/role-forms module-feature-interface? module-build-role-kind module-build-declaration? module-build-static-spec)
        :tao3k/yuanxu/module-system/source/admission
        :tao3k/yuanxu/module-system/source/preparation
        (only-in :tao3k/yuanxu/module-system/source/role-preludes
                 current-yuanxu-role-preludes yuanxu-synthesized-role-prelude-path?)
        (only-in :tao3k/yuanxu/module-system/source/build-binding
                 current-module-build-resolver current-module-build-phase? current-module-ffi-build)
        (only-in :tao3k/yuanxu/module-system/source/deferred-declaration
                 current-module-role-resolver module-role-values
                 wrapper-delivery? wrapper-delivery-value)
        :tao3k/yuanxu/module-system/source/objects
        (only-in :tao3k/yuanxu/module-system/building/source-closure for-each-build-module)
        (only-in :tao3k/yuanxu/module-system/building/source-package
                 package-library-prefix module-build-source-path module-build-library-source-path module-build-import-identity call-with-build-source-fallbacks))
(import :tao3k/yuanxu/module-system/source/reader-support
        :tao3k/yuanxu/module-system/source/reader-evaluation
        :tao3k/yuanxu/module-system/source/import-provenance
        :tao3k/yuanxu/module-system/source/configuration-reader
        :tao3k/yuanxu/module-system/source/reader-session
        :tao3k/yuanxu/module-system/source/reader-preparation
        :tao3k/yuanxu/module-system/source/reader-guards)
(export reader-read-publication)

(def (reader-read-publication (session : reader-session) source-value (source-prefix #f) (consume #f) (discovered #f))
  (with-catch
   (lambda (exception) (set! (reader-session-refused? session) #t) (raise exception))
   (lambda ()
     (def located? (and source-prefix #t))
     ;; The runtime directory linker supplies this PRIVATE closed prefix:
     ;; its metadata guard followed by inert init/directory location.
     ;; Share the existing pure observation window with our FULL entry guard,
     ;; then END it before policy admission, macros or initialization.
     ;; No check/bytes survive into the publication body or its caller.
     (when located?
       (set! source-value
         (call-with-module-source-read-cache
           (lambda ()
             (let (source (source-prefix))
               (parameterize ((current-module-source-phase 'declaration-before)) (reader-current! session))
               source))))
       ;; Deferred Build resolvers share this lexical frame. The consumed
       ;; private caller continuation is not part of their source support.
       (set! source-prefix #f))
     (when (current-module-source-observer)
       ((current-module-source-observer)
         (list 'publication-start (yuanxu-module-source-ref-value source-value)) 1))
     (unless located?
       (parameterize ((current-module-source-phase 'declaration-before)) (reader-current! session)))
     (let* ((prepared (or discovered (reader-prepare-publication session source-value)))
            (interface-path (path-normalize (yuanxu-module-source-ref-value source-value)))
            (root (path-directory interface-path))
            (tree-row (assq 'collection-root (yuanxu-module-source-ref-metadata source-value)))
            (tree (and tree-row (path-normalize (cdr tree-row))))
            (source-tree-row (assq 'source-tree (yuanxu-module-source-ref-metadata source-value)))
            (source-tree (and source-tree-row (cdr source-tree-row)))
            (package-input (find (lambda (row) (and (cdr row) (string=? (path-strip-directory (car row)) "gerbil.pkg")))
                                 (.ref prepared 'source-inputs)))
            (package-root (and package-input (path-normalize (path-directory (car package-input)))))
            ;; Source authority comes from the owning directory Context,
            ;; independently of a nested compiler package/prelude boundary.
            (repository-root
              (let (origin (assq 'kernel-root (yuanxu-module-source-ref-metadata source-value)))
                (and origin (cdr origin))))
            ;; Compiler package metadata does not grant source authority.
            ;; A directory window carries its declared origin explicitly;
            ;; a bare SourceRef grants only its own Module's source scope.
            (kernel-root repository-root)
            (kernel-depth 0)
            (directory (make-temporary-file-name "publication-reader-"))
            (prefix (symbol->string (gensym 'publication-reader-)))
            (wrappers (make-hash-table)) (artifacts (make-hash-table))
            (completed (make-hash-table-eq))
            (input-values '()) (input-paths (make-hash-table)) (gerbil-import (current-expander-module-import))
            (gerbil-compile (current-expander-compile)) (gerbil-eval (current-expander-eval)))
       (def interface-wrapper #f)
       (def interface-context #f)
       (def delivered #f)
       (def delivered-interface? #f)
       (def feature-inputs #f)
       (def reading-feature? #f)
       (def imported-owners (make-hash-table-eq))
       (def owner-order '())
       ;; Runtime import provenance is separate from compiler-tool authority.
       ;; Only the real admitted import below can enroll a Context; names or
       ;; artifact suffixes supplied by a caller cannot create this evidence.
       (def runtime-imports (make-hash-table-eq))
       (def (runtime-context? context) => :boolean
         (if (or (and (module-context? context)
                      (captured-import-context? (reader-session-compiler-contexts session) context)
                      (let (path (module-context-path context))
                        (and (string? path) (string=? (path-extension path) ".ssi"))))
                 (let (origin (hash-get runtime-imports context))
                   (and origin
                        (begin
                          (require-read-route! 'compiler-module-cache __module-registry #f)
                          (if (and (eq? (car origin) (expander-context-id context))
                                   (equal? (cdr origin) (module-context-path context))
                                   (eq? context (or (hash-get __module-registry (cdr origin))
                                                    (hash-get __module-registry (path-normalize (cdr origin))))))
                            #t (error "runtime import context changed"))))))
           #t #f))
       (def (publication-inputs)
         (reverse
           (if feature-inputs
             (filter (lambda (input) (not (hash-key? feature-inputs (.ref input 'path)))) input-values)
             input-values)))
       (def with-reader-evaluation
         (make-reader-evaluation-scope artifacts completed
           (lambda (context action)
             (call-with-collected-module-sources
               (lambda (sources-current!)
                 (call-with-publication-reads action
                   (lambda (results reads-current! _roots)
                     ;; The exact Interface wrapper is never registered with
                     ;; a private role source and owner. Its publication
                     ;; keeps the original source/return checks, but the role
                     ;; transfer index cannot consume its initializer guard.
                     (unless (eq? context interface-context)
                       (hash-put! (reader-session-kernel-initializers session) context
                         (lambda () (reads-current!) (sources-current!))))
                     (if (and (pair? results) (null? (cdr results)) (wrapper-delivery? (car results)))
                       (begin
                         (unless (and (eq? context interface-context) (not delivered))
                           (error "unexpected private Interface delivery" (module-context-path context)))
                         (set! delivered (car results))
                         (set! delivered-interface? #t)
                         ;; Gerbil's initializer promise must not retain the delivered value.
                         (list (void)))
                       results))))))
           runtime-context?
           (lambda (context)
             ;; A delayed role can be initialized while reading a later
             ;; publication. Its wrapper belongs to the session, even after
             ;; the earlier publication's temporary directory is removed.
             (let (input (hash-get (reader-session-kernel-inputs session) context))
               (and input (.ref input 'path))))))
       (def (write-wrapper path forms runtime-identity)
         (using ((path : :string) (forms : :list) (runtime-identity : :symbol))
           (let* ((name (string-append (number->string (hash-length wrappers)) "-" (path-strip-directory path)))
                (target (path-expand name directory)))
           (call-with-output-file target
             (lambda (port)
               ;; Preserve runtime relative-symbol import resolution. Only the
               ;; private namespace/filename changes, not its package parent.
               (write 'package: port) (display " " port)
               (write (path-strip-trailing-directory-separator
                        (path-directory (symbol->string runtime-identity))) port)
               (newline port)
               (write 'namespace: port) (display " " port)
               (write (string-append prefix "/" (path-strip-extension name)) port) (newline port)
               (for-each (lambda (form) (write form port) (newline port)) forms)))
           (register-reader-wrapper! artifacts target path)
           (hash-put! wrappers path target) target)))
       (def (import-wrapper target reload?)
         (using (target : :string)
           (unless (hash-key? artifacts (path-normalize target))
           (error "reader cannot import an unregistered wrapper" target))
         ;; Only the entry has private-path authority. Its dependency imports stay
         ;; with this reader, including nested readers invoked during initialization.
         (parameterize ((current-expander-module-import publication-import))
           (core-import-module target reload?))))
       (def (record-owner! owner)
         (when (and owner (not reading-feature?))
           (let (identity (.ref owner 'identity))
             (unless (or (eq? identity (.ref prepared 'identity))
                         (hash-key? imported-owners identity))
               (hash-put! imported-owners identity #t)
               (set! owner-order (cons identity owner-order))))))
       (def (record-input! input)
         (using (input :~ object?)
           (let (path (.ref input 'path))
           (when (and feature-inputs (not reading-feature?))
             (hash-remove! feature-inputs path))
           (unless (hash-key? input-paths path)
             (when reading-feature? (hash-put! feature-inputs path #t))
             ;; The existing uniqueness index owns the input itself.
             ;; Runtime imports recurse before returning: a role need not
             ;; remain the head of input-values when its context arrives.
             (hash-put! input-paths path input)
             (reader-enroll-candidate! session (.ref input 'admit-current) input)
             (set! input-values (cons input input-values))))))
       (def (record-data! file text)
         (using ((file : :string) (text : :string))
           (def asset-owner (and source-tree ((.ref source-tree 'locate-owner) file)))
         (def asset-root (if asset-owner (.ref asset-owner 'root) root))
         (def relative
           (let (prefix (string-append (path-strip-trailing-directory-separator asset-root) "/"))
             (unless (string-prefix? prefix file)
               (error "configuration asset leaves its Module" file root))
             (substring file (string-length prefix) (string-length file))))
         ;; No escaping directory symlinks, even when the final file is regular.
         (let walk ((directory asset-root) (parts (string-split relative #\/)))
           (let (next (path-expand (car parts) directory))
             (unless (eq? (module-source-type next) (if (pair? (cdr parts)) 'directory 'regular))
               (error "configuration asset must be owner-confined and regular" file))
             (when (pair? (cdr parts)) (walk next (cdr parts)))))
         (def observations (list (cons file (string-copy text))))
         (def (asset-current!)
           (module-source-admit-current! observations "selected configuration asset changed"))
         (asset-current!)
         (unless (hash-key? input-paths file)
           (reader-session-add-guard! session
             (make-source-preparation #f asset-current! #f file asset-current! #f (lambda () #t)))
           (record-input!
             (.o kind: 'data path: file relative-path: relative
                 owner: (if asset-owner (.ref asset-owner 'identity) (.ref prepared 'identity))
                 source-inputs: observations admit-current: asset-current!)))))
       (def (within? directory path)
         (using ((directory : :string) (path : :string))
           (if (string-prefix? (string-append (path-strip-trailing-directory-separator directory) "/") path) #t #f)))
       (def (captured-source-context path)
         ;; A declared package source may already have a native Context in
         ;; the compiler closure. Preserve that Context's generative types;
         ;; neither a guessed checkout root nor its namespace is authority.
         (using (path : :string)
           (and kernel-root (within? kernel-root path)
              (not (member path (.ref prepared 'role-sources)))
              (not (equal? path (.ref prepared 'build-source)))
              (begin
                (when source-tree (record-owner! ((.ref source-tree 'locate-owner) path)))
                (let-values (((_prelude identity _namespace _body) (core-read-module/sexp path)))
                  (let (context (hash-get (reader-session-tool-contexts session) identity))
                    (and context
                         (captured-import-context? (reader-session-compiler-contexts session) context)
                         (equal? path (module-build-source-path context kernel-root))
                         context)))))))
       (def (tool-context context reload?)
         (module-source-measure-operation 'reader-tool-context
           (lambda () (admit-tool-context context reload?))))
       (def (admit-tool-context context reload?)
         (when reload? (error "compiler tool reload requires a fresh publication reader"))
         (let (expected (hash-get (reader-session-tool-contexts session) (expander-context-id context)))
           (unless (captured-import-context? (reader-session-compiler-contexts session) context)
             ;; Preserve the strict runtime identity check and report both
             ;; origins so source/compiled aliases can be diagnosed.
             (error "compiler tool context changed during publication"
               (expander-context-id context)
               (and (module-context? context) (module-context-path context))
               (and (module-context? expected) (module-context-path expected)))))
         ;; This walk is a pure source check, not expansion. Shared tool
         ;; ancestors must not reread the same bytes once per import edge.
         ;; End the observation scope before returning to gerbil-import.
         (def (visit-tool-input input execution?)
               ;; The explicit Gerbil bootstrap includes shared JSON artifact
               ;; definitions beside the JSON Module. Directory ownership
               ;; alone does not make those canonical libraries a role.
               ;; Actual publication roles (including deferred Build) must
               ;; never become implicit compiler capabilities.
               (using ((input :~ object?) (execution? : :boolean))
             (def path (path-normalize (.ref input 'path)))
               (when (or (equal? path interface-path)
                         (member path (.ref prepared 'role-sources))
                         (equal? path (.ref prepared 'build-source)))
                 (error "compiler tool cannot depend on Module implementation" path))
               (when (and execution? ((reader-session-candidate session)))
                 (record-source-observations! (candidate-support-tools ((reader-session-candidate session)))
                   (.ref input 'source-inputs)))
               ;; Gerbil tool sources remain guarded in tool-observations.
               ;; Only this repository's sources become compiler entries;
               ;; a contribution must not rebuild its installed Core libraries.
               (when (and kernel-root
                          (within? kernel-root path)
                          ;; A linked Gerbil can be nested in a consumer's
                          ;; .data tree. Filesystem containment does not
                          ;; transfer its runtime compiler package ownership.
                          (let (prefix (package-library-prefix kernel-root))
                            (and prefix
                                 (string-prefix? prefix
                                   (symbol->string (.ref input 'compiler-identity))))))
                 ;; An explicit owner may be a different checkout from this
                 ;; interpreter's compile anchor. Bind its verified input to
                 ;; the SAME captured native Context, never re-evaluate tools
                 ;; merely because their source spelling changed. The private
                 ;; preparation association, not a matching name, is authority.
                 (let* ((native (hash-get (reader-session-tool-contexts session) (.ref input 'compiler-identity)))
                        (previous (hash-get (reader-session-tool-paths session) path)))
                   (unless (and native (captured-import-context? (reader-session-compiler-contexts session) native)
                                (eq? input (compiler-tool-input native path)))
                     (error "owned compiler source has competing native contexts" path))
                   (when (and previous (not (eq? previous native)))
                     (error "owned compiler source has competing native aliases" path))
                   ;; Keep an authenticated owner source in the currentness
                   ;; guard even when its runtime Context is an installed
                   ;; prerequisite. Only source Contexts contribute targets.
                   (let (origin (module-context-path native))
                     (if (and (string? origin)
                              (member (path-extension origin) '(".ss" ".scm" ".sld")))
                       (record-input! input)
                       (let ((rows (.ref input 'source-inputs))
                             (candidate ((reader-session-candidate session))))
                         (record-source-observations! (reader-session-tool-observations session) rows)
                         (when candidate
                           (record-source-observations! (candidate-support-tools candidate) rows)))))
                   (hash-put! (reader-session-tool-paths session) path native)))))
         (parameterize ((current-module-source-phase 'compiler-import))
           (call-with-module-source-read-cache
            (lambda ()
             (admit-compiler-inputs! context (reader-session-tool-dependencies session)
               (lambda (input) (visit-tool-input input #t)))
             (when kernel-root
               (for-each (lambda (input) (visit-tool-input input #f))
                 ((reader-session-tool-dependencies session) context kernel-root))))))
         context)
       (def (source-wrapper original-path allowed-root)
         (using ((original-path : :string) (allowed-root : :string))
           (let (path (path-normalize original-path))
           (when (equal? path interface-path)
             (error "publication bootstrap cannot import its own interface" interface-path))
           (or (hash-get wrappers path)
               (let (input (module-source-measure-operation 'reader-private-prepare
                              (lambda () (yuanxu-prepare-module-private-source allowed-root original-path void
                                           capture: (cut reader-capture-input session <...>)))))
                 (reader-add-input-guard! session input)
                 (record-input! input)
                 (write-wrapper path (reader-body (.ref input 'compiler-forms)) (.ref input 'compiler-identity)))))))
       (def (library-kernel path)
         (using (path : :string)
           (or (and kernel-root (within? kernel-root path)
                  (or source-tree (not tree) (not (within? tree path)))
                  kernel-root)
             (and source-tree ((.ref source-tree 'package-kernel) path)))))
       (def (shared-context original-path owner-root reload? (shared? #t))
         (using ((original-path : :string) (owner-root : :string) (shared? : :boolean))
           (let* ((path (path-normalize original-path))
                (retained
                 (or (hash-get (reader-session-kernel-contexts session) path)
                     (and (reader-session-previous-context session) source-tree (not reload?)
                       ((reader-session-previous-context session) path
                         (lambda (input-path)
                           (let (owner ((.ref source-tree 'locate-owner) input-path))
                             (if owner (list (.ref owner 'identity) (.ref owner 'root))
                               (let (kernel (library-kernel input-path))
                                 (and kernel (list 'library kernel))))))
                         (lambda (path child)
                           (let (existing (hash-get (reader-session-kernel-contexts session) path))
                             (or (not existing) (eq? existing child))))
                         (lambda (child input owner assets initialization-current!)
                           (unless (hash-key? (reader-session-kernel-inputs session) child)
                             (set! (reader-session-kernel-source-count session) (+ (reader-session-kernel-source-count session) 1))
                             (hash-put! (reader-session-kernel-contexts session) (.ref input 'path) child)
                             (hash-put! (reader-session-kernel-inputs session) child input)
                             (hash-put! (reader-session-kernel-owners session) child owner)
                             (hash-put! (reader-session-kernel-data session) child assets)
                             (hash-put! (reader-session-kernel-initializers session) child initialization-current!)
                             (reader-add-input-guard! session input)
                             ;; Initialization support remains live after the
                             ;; transfer. A successful handoff is not approval
                             ;; for a later source or receiver mutation.
                             (reader-session-add-guard! session
                               (make-source-preparation #f #f #f #f initialization-current! #f #f))
                             (for-each (lambda (asset)
                                         (reader-add-input-guard! session asset)
                                         (record-input! asset)) assets))
                           (reader-enroll-candidate! session initialization-current!))
                         (lambda (child)
                           (and (captured-import-context? (reader-session-compiler-contexts session) child)
                                (begin (tool-context child #f) #t)))
                         (lambda (child origin)
                           (def origins (reader-session-native-contexts session))
                           (def prior (hash-get origins child))
                           (def retained! (and prior (cdr prior)))
                           (def (check!)
                             (unless (registered-native-context-current? child origin)
                               (error "transferred runtime context changed" (car origin) (cdr origin))))
                           (unless retained!
                             (hash-put! origins child (cons origin check!))
                             (reader-session-add-guard! session
                               (make-source-preparation #f #f #f #f check! #f #f)))
                           (reader-enroll-candidate! session (or retained! check!)))))))
                (context
                 (or retained
                     (let (target (source-wrapper original-path owner-root))
                       (dynamic-wind
                        (lambda () (when shared? (set! kernel-depth (+ kernel-depth 1))))
                        (lambda ()
                          (when (current-module-source-observer)
                            ((current-module-source-observer)
                              (list 'compiler-source-import-start path) 1))
                          (let (context (module-source-measure-operation 'reader-role-import
                                           (lambda () (import-wrapper target reload?))))
                            (when (current-module-source-observer)
                              ((current-module-source-observer)
                                (list 'compiler-source-import-end path
                                      (expander-context-id context)) 1))
                            ;; A canonical Gerbil expander context must never acquire
                            ;; private-source registration. The closure cut
                            ;; relies on this identity invariant, not a name.
                            (when (captured-import-context? (reader-session-compiler-contexts session) context)
                              (error "private source resolved to canonical compiler tool" path))
                            (hash-put! (reader-session-kernel-contexts session) path context)
                            (let ((input (hash-get input-paths path))
                                  (new? (not (hash-key? (reader-session-kernel-inputs session) context))))
                              (unless (and input (equal? (.ref input 'path) path))
                                (error "private source input identity changed" path))
                              ;; Reuse the existing per-publication index;
                              ;; do not read every unrelated input's slots
                              ;; into the runtime dependency frame.
                              (when new?
                                (set! (reader-session-kernel-source-count session)
                                  (1+ (reader-session-kernel-source-count session))))
                              (hash-put! (reader-session-kernel-inputs session) context input)
                              (when source-tree
                                (let (owner ((.ref source-tree 'locate-owner) path))
                                  (hash-put! (reader-session-kernel-owners session) context
                                    (if owner (list (.ref owner 'identity) (.ref owner 'root))
                                      (let (kernel (library-kernel path))
                                        (and kernel (list 'library kernel)))))))
                              ;; The progress table caps distinct keys. Reuse
                              ;; this Reader's key and count each new import
                              ;; only after its source owner is recorded.
                              (when new?
                                (execution-progress! (reader-session-kernel-progress-key session)
                                  (reader-session-kernel-source-count session))))
                            context))
                        (lambda () (when shared? (set! kernel-depth (- kernel-depth 1)))))))))
           (call-with-module-source-read-cache
             (lambda ()
               (reader-for-each-kernel-context (reader-session-compiler-contexts session) context
                 (lambda (child)
                   (let (input (hash-get (reader-session-kernel-inputs session) child))
                     (when input
                       ;; A retained import must also be authorized by
                       ;; this publication's selected source tree. The
                       ;; input's byte check cannot detect disabled or
                       ;; unselected owners in that tree.
                       (when (and retained source-tree)
                         (record-owner! ((.ref source-tree 'locate-owner) (.ref input 'path))))
                       (record-input! input)
                       ;; A retained context is usable only after its
                       ;; ACTUAL transitive input support passes afresh.
                       ((.ref input 'admit-current))))))))
           context)))
       ;; Read an explicit bootstrap declaration without forcing the owner's
       ;; Interface, which may itself import the FFI library.
       (def (ffi-declaration owner)
         (using (owner :~ object?)
           (def owner-root (.ref owner 'root))
         (def build-file (path-expand "build.ss" owner-root))
         (and (eq? (module-source-type build-file) 'regular)
              (let* ((text (module-source-read build-file))
                     (forms (call-with-input-string text read-all))
                     (declaration (find module-build-declaration? forms)))
                (and declaration (memq 'ffi: (cddr declaration))
                     (let ((input (yuanxu-prepare-module-private-source owner-root build-file void))
                           (observations (make-hash-table)))
                       (unless (eq? (module-build-role-kind forms) 'make-parameters)
                         (error "FFI requires one Module Build declaration" build-file))
                       ;; An import can reach this Build before its Interface
                       ;; has its own reader. Use the same source policy then.
                       (unless (equal? build-file (.ref prepared 'build-source))
                         ((.ref yuanxu-default-module-style-policy 'validate)
                          yuanxu-default-module-style-policy (.ref owner 'identity) owner-root
                          (lambda (file)
                            (def bytes (module-source-read file))
                            (record-source-observations! observations (list (cons file bytes)))
                            bytes)))
                       (record-source-observations! observations (list (cons build-file text)))
                       (module-source-admit-current! (hash->list observations) "FFI Build declaration changed")
                       ;; This Build is a separate module evaluation, even
                       ;; when an enclosing dependency expands a phase import.
                       (def build
                         (with-catch
                           (lambda (cause) (error "cannot evaluate FFI Build" build-file cause))
                           (lambda ()
                             (parameterize ((current-expander-module-import gerbil-import)
                                            (current-expander-compile gerbil-compile)
                                            (current-expander-eval gerbil-eval)
                                            (current-expander-compiling? #f)
                                            (current-expander-phi 0)
                                            (current-expander-marks '())
                                            (current-expander-path '())
                                            (current-import-expander-phi #f)
                                            (current-export-expander-phi #f))
                               (module-prepared-source-binding input 'Build
                                 import-provenance: (reader-import-provenance)
                                 source-inputs: (cut record-source-observations! observations <>))))))
                       (validate ModuleBuildContract build)
                       (cons (module-build-ffi-targets build) (hash->list observations))))))))
       (def (reader-import-provenance)
         (list (reader-session-tool-contexts session) (reader-session-tool-paths session)
               (reader-session-tool-dependencies session) (reader-session-tool-observations session)
               (reader-session-compiler-contexts session)))
       (def (load-ffi-product path owner selected observations compile)
         (using ((path : :string) (owner :~ object?) (observations : :list) (compile : :procedure))
           (def input
           (yuanxu-prepare-module-private-source (.ref owner 'root) path void
             capture: (cut reader-capture-input session <...>)))
         (def identity (.ref input 'compiler-identity))
         (def package (.ref input 'package-root))
         (unless package (error "FFI target has no Gerbil package" path))
         (def prefix (package-library-prefix package))
         (unless prefix (error "FFI target has no Gerbil package prefix" path))
         (def name (build-target-name identity (path-strip-trailing-directory-separator prefix)))
         (unless (equal? path (path-normalize (path-expand (string-append name ".ss") package)))
           (error "FFI target and compiler identity disagree" path identity))
         (def target
           (resolve-make-target-inputs
             (if (string? selected) name (cons* 'gxc: name (cddr selected)))
             package (lambda (row) (set! observations (cons row observations)))))
         (def (current!)
           ((.ref input 'admit-current))
           (module-source-admit-current! observations "FFI Build input changed"))
         (record-input! input)
         (reader-add-input-guard! session input)
         (reader-session-add-guard! session (make-source-preparation #f #f #f #f current! #f #f))
         (reader-enroll-candidate! session current!)
         (current!)
         (reader-open-boundary! session (list 'ffi-build path))
         (def output (build-output-directory))
         (call-with-selected-output-lock output
           (lambda ()
             (parameterize ((current-expander-module-import core-import-module)
                            (current-expander-context (make-top-context))
                            (current-expander-compile gerbil-compile)
                            (current-expander-eval gerbil-eval))
               (current!)
               (compile package target)
               (current!)
               (def context (core-import-module (require-build-interface! identity output)))
               (current!)
               context)))))
       (def (ffi-import path owner reload?)
         (using (path : :string)
           (def compile (current-module-ffi-build))
         (and compile owner
              (let* ((root (.ref owner 'root))
                     (inputs (reader-session-preparations session))
                     (key (cons 'ffi-build root))
                     (declaration
                       (if (hash-key? inputs key) (hash-ref inputs key)
                         (let (value (ffi-declaration owner))
                           (hash-put! inputs key value)
                           value))))
                (and declaration
                     (let (target (find (lambda (row)
                                          (let (name (if (string? row) row (cadr row)))
                                            (equal? path (path-expand (string-append name ".ss") root))))
                                        (car declaration)))
                       (and target
                            (let (key (cons 'ffi-product path))
                              (when reload? (error "FFI reload requires a fresh build invocation" path))
                              (def context
                                (or (hash-get inputs key)
                                    (let (result (load-ffi-product path owner target (cdr declaration) compile))
                                      (hash-put! inputs key result)
                                      result)))
                              context))))))))
       (def (source-context original-path reload?)
         (using (original-path : :string)
           (let (path (path-normalize original-path))
           (cond
            ((equal? path interface-path)
             (error "publication bootstrap cannot import its own interface" interface-path))
            ((hash-get (reader-session-tool-paths session) path)
             => (lambda (context) (tool-context context reload?)))
            ((captured-source-context path)
             => (lambda (context) (tool-context context reload?)))
            ((within? root path)
             (when (> kernel-depth 0) (error "shared source cannot depend on Module implementation" path))
             ;; A nested declared window/Interface may introduce another
             ;; owner inside this directory. Never bypass that boundary by
             ;; treating every descendant as this Module's private library.
             (let (owner (and source-tree ((.ref source-tree 'locate-owner) path)))
               (record-owner! owner)
               (or (ffi-import path owner reload?)
                   (if (and owner (not (equal? (path-strip-trailing-directory-separator root)
                                              (path-strip-trailing-directory-separator (.ref owner 'root)))))
                     (shared-context original-path (.ref owner 'root) reload?)
                     (shared-context original-path root reload? #f)))))
            ((and source-tree ((.ref source-tree 'locate-owner) path))
             => (lambda (owner)
                 (record-owner! owner)
                 (or (ffi-import path owner reload?)
                     (shared-context original-path (.ref owner 'root) reload?))))
            ;; The directory source-tree above has already refused actual
            ;; unselected/disabled Interface owners. An ownerless library
            ;; may therefore use the SAME package-kernel route across window
            ;; prefixes too. Bare SourceRefs retain their original boundary.
            ((library-kernel path)
             => (lambda (kernel)
                  ;; Only an actual import can bring an ownerless library into
                  ;; the selected graph. Retain its canonical binding and guards
                  ;; when the library belongs to another declared package.
                  (when (and source-tree
                             (or (not (equal? kernel kernel-root))
                                 ((.ref source-tree 'within-window?) path)))
                    (unless (reader-prepare-public-dependency session path)
                      (public-dependency-input path #f #t)
                      (error "public source identity changed" path)))
                  (shared-context original-path kernel reload?)))
            (else
             ;; Public dependencies may expand a relative source import
             ;; before an Gerbil expander context has been cached. Reuse the canonical
             ;; library only if its declared identity resolves to this exact
             ;; source; a namespace label or arbitrary external path is not
             ;; sufficient. Core sources still use the confined paths above.
             (let (input (reader-prepare-public-dependency session path))
               (unless input
                 (error "source import leaves its Module and package kernel"
                        path (list 'module-root root 'kernel-root kernel-root
                                   'module-tree tree)))
               (when reload? (error "public dependency reload requires a fresh environment"))
               (let* ((id (.ref input 'compiler-identity))
                      (known (hash-get (reader-session-tool-contexts session) id))
                      (known-path (and known (module-context-path known))))
                 ;; Gerbil catalog membership is an exact context + path
                 ;; capability, not a namespace spelling. Returning this
                 ;; already imported context cannot run a new initializer.
                 (if (and known (string? known-path)
                          (equal? path (path-normalize known-path)))
                   (begin
                     (call-with-module-source-read-cache
                       (lambda ()
                         (for-each-build-module known
                           (lambda (child)
                             (let ((file (module-context-path child))
                                   (identity (expander-context-id child)))
                               (cond
                                ((captured-import-context?
                                   (reader-session-compiler-contexts session) child)
                                 (tool-context child #f))
                                ((and (string? file) (string=? (path-extension file) ".ss"))
                                 (unless (reader-prepare-public-dependency session (path-normalize file))
                                   (error "Gerbil dependency source identity changed" file)))))))))
                     known)
                   (begin
                     ;; A new canonical public initializer is OPEN before
                     ;; runtime expansion, including its transitive macros.
                     (when ((reader-session-candidate session))
                       (reader-open-boundary! session (list 'public-source path id known-path)))
                     (parameterize ((current-expander-module-import gerbil-import))
                       (gerbil-import original-path #f)))))))))))
       (def role-kind (.ref prepared 'build-role-kind))
       (def (check-build-role!)
         (case role-kind
           ((package-script)
            (error "defbuild-script belongs to the package entry" interface-path))
           ((invalid)
            (error "Module build.ss requires one POO .def Build declaration" interface-path))))
       (def (resolve-build/in-context!)
         (check-build-role!)
         (let* ((path (.ref prepared 'build-source))
                (static-result
                  (and (not (current-module-source-observer))
                       (call-with-module-source-read-cache
                         (lambda ()
                           (parameterize ((current-module-source-phase 'build-role-before))
                             (reader-current! session))
                           (let* ((input (yuanxu-prepare-module-build-source path void))
                                  (text (cdr (car (.ref input 'source-inputs))))
                                  (forms (with-catch (lambda (_) #f)
                                           (lambda () (call-with-input-string text read-all))))
                                  (parsed (and forms (module-build-static-spec forms))))
                             (and parsed
                                  (begin
                                    (record-source-observations!
                                      (reader-session-tool-observations session)
                                      (.ref input 'source-inputs))
                                    (let ((script (.o (spec := (car parsed)))))
                                      (if (cdr parsed)
                                        (.o (defbuild-script := script) (ffi-targets := (cdr parsed)))
                                        (.o (defbuild-script := script))))))))))))
           (or static-result
               (call-with-module-source-callback
                 (lambda ()
                   (parameterize ((current-module-source-phase 'build-role-before)) (reader-current! session))
                   (let* ((input (yuanxu-prepare-module-build-source path void))
                          (related (map (lambda (file)
                                          (yuanxu-prepare-module-build-source file void))
                                        (.ref prepared 'role-sources))))
                     (def init-source (assq 'init-source (yuanxu-module-source-ref-metadata source-value)))
                     (let (value (module-prepared-source-binding input 'Build related role-imports?: #t
                       init-source: (and init-source (path-normalize (cdr init-source)))
                       import-provenance: (reader-import-provenance)
                       shared-contexts: (reader-session-kernel-contexts session) shared-inputs: (reader-session-kernel-inputs session)
                       source-inputs: (cut record-source-observations! (reader-session-tool-observations session) <>)
                       private-sources: (filter (lambda (entry)
                         (and (not (and (.slot? entry 'kind) (eq? (.ref entry 'kind) 'data)))
                              ;; Reuse the exact admitted publication closure, including
                              ;; its kernel dependencies. Restricting this to owner roles
                              ;; loses their transitive imports once interception remains
                              ;; active. Gerbil tools retain their canonical checked contexts.
                              (not (hash-key? (reader-session-tool-paths session) (path-normalize (.ref entry 'path))))
                              (not (member (path-normalize (.ref entry 'path))
                                           (map path-normalize (.ref prepared 'role-sources))))))
                         input-values)))
                       (parameterize ((current-module-source-phase 'build-role-after)) (reader-current! session)) value)))))))
       (def (resolve-build!)
         (with-module-sources resolve-build/in-context!))
       (def build-role (and role-kind (.o value: (resolve-build!))))
       (def (make-spec)
         (def build (validate ModuleBuildContract (module-build-role-spec build-role)))
         (append (module-build-ffi-targets build) (.ref (.ref build 'defbuild-script) 'spec)))
       (def (module-build-role-spec role)
         (using (role :~ object?)
           (unless (current-module-build-phase?)
           (error "Build is available only in the Module build-publication phase"))
         (.ref role 'value)))
       (def deferred-roles (.ref prepared 'deferred-roles))
       (def (admit-compiled-context! context) => :boolean
         (def origin (module-context-path context))
         (if (and (string? origin) (string=? (path-extension origin) ".ssi")
                  (begin
                    (reader-session-admit-native-context! session context)
                    (unless (runtime-context? context)
                      (hash-put! runtime-imports context
                        (cons (expander-context-id context) (string-copy origin)))
                      (let (current! (lambda () (runtime-context? context)))
                        (reader-session-add-guard! session
                          (make-source-preparation #f #f #f #f current! #f #f))
                        (reader-enroll-candidate! session current!)))
                    (runtime-context? context)))
           #t #f))
       (def compiled-import (reader-compiled-import-observer admit-compiled-context!))
       (def (publication-import path (reload? #f))
         (def context (import-request path reload?))
         (admit-compiled-context! context)
         context)
       (def (import-request path reload?)
         (let* ((request (syntax-e path))
                (tool (and (not reload?) (not (current-module-source-observer))
                           (eq? gerbil-import core-import-module)
                           (string? request)
                           (string=? (path-extension request) ".ssi")
                           (hash-get (reader-session-tool-paths session) request)))
                (origin (and tool (hash-get (reader-session-compiler-contexts session) tool))))
           ;; Gerbil passes the resolved path to its import hook. An exact
           ;; registered tool cannot contribute a selected source role. Keep
           ;; its live Context and tool-source checks without reparsing the
           ;; installed interface solely to classify the same import again.
           (if (and origin (equal? request (cdr origin))
                    (registered-native-context-current? tool origin)
                    (equal? request
                      (core-resolve-library-module-path
                        (string->symbol (string-append ":" (symbol->string (car origin)))))))
             (let (context (gerbil-import request))
               (unless (eq? context tool)
                 (error "compiler tool context changed during publication" request))
               (tool-context context #f))
             (resolve-import-request path reload?))))
       (def (resolve-import-request path reload?)
         ;; Native import arguments may carry syntax/source locations. Resolve
         ;; file requests before importing: expansion can execute initializers.
         (def requested (syntax-e path))
         (def resolved
           (and (string? requested)
                (module-source-measure-operation 'reader-source-resolution
                  (lambda () (path-normalize (core-resolve-module-path path))))))
         ;; Resolve only declared, selected owners before importing native
         ;; metadata. Loading an old .ssi first can run its initializer before
         ;; the selected source receives its currentness/identity checks.
         (def requested-identity (module-build-import-identity path))
         (def selected-source
           (and source-tree requested-identity
                (not (hash-key? (reader-session-tool-contexts session) requested-identity))
                (let loop ((roots (.ref source-tree 'package-roots)))
                  (and (pair? roots)
                       (or (let (source (module-build-library-source-path requested-identity (car roots)))
                             (and source ((.ref source-tree 'locate-owner) source) source))
                           (loop (cdr roots)))))))
         (cond
          (selected-source
           (module-source-measure-operation 'reader-source-import
             (lambda () (source-context selected-source reload?))))
          ((and resolved (hash-key? artifacts resolved))
           (module-source-measure-operation 'reader-wrapper-expansion
             (lambda ()
               ;; This exact wrapper belongs to this reader. Delegating its
               ;; path to a parent reader incorrectly applies the parent's
               ;; package confinement to a child publication. Keep our import
               ;; interceptor active for its dependencies, while Gerbil expands
               ;; only the registered entry itself.
               (def context (import-wrapper resolved reload?))
               (when (equal? resolved interface-wrapper) (set! interface-context context))
               context)))
          ((and resolved (yuanxu-synthesized-role-prelude-path? resolved))
           (module-source-measure-operation 'reader-wrapper-expansion
             (lambda ()
               ;; Core-synthesized per-role prelude for this selection epoch.
               ;; Keep publication-import active so its selected-module imports
               ;; resolve through the same source/compiled admission boundary.
               (parameterize ((current-expander-module-import publication-import))
                 (core-import-module resolved reload?)))))
          ((and resolved (string=? (path-extension resolved) ".ss"))
           (module-source-measure-operation 'reader-source-import
             (lambda () (source-context resolved reload?))))
          (else
           ;; Compiled libraries must retain their canonical Gerbil
           ;; import closure. Redirect only the caller's source
           ;; binding, never imports inside a compiled library.
           (when ((reader-session-candidate session))
             (let* ((requested (syntax-e path))
                    (text (and (symbol? requested) (symbol->string requested)))
                    (id (and text (> (string-length text) 1)
                             (char=? (string-ref text 0) #\:)
                             (string->symbol (substring text 1 (string-length text))))))
               (unless (or (and id (hash-get (reader-session-tool-contexts session) id))
                           (and (string? requested)
                                (hash-get (reader-session-tool-paths session) (path-normalize requested))))
                 (reader-open-boundary! session (list 'uncatalogued-import path id)))))
           (let* ((context (module-source-measure-operation 'reader-compiled-import
                             (lambda () (parameterize ((current-expander-module-import gerbil-import))
                               (compiled-import path reload?)))))
                  (identity (expander-context-id context))
                  (artifact-path (module-context-path context))
                  ;; Captured tools already carry their exact runtime
                  ;; identity. Do not parse their optional checkout merely
                  ;; to discover that the tool branch below needs no owner
                  ;; lookup. tool-context separately handles explicit build
                  ;; source demand and its fresh original input guards.
                  (owned-path
                    (and (not (hash-key? (reader-session-tool-contexts session) identity))
                         (and (string? artifact-path)
                              (string=? (path-extension artifact-path) ".ss")
                              artifact-path)))
                  (selected-path
                    (and source-tree
                         (or owned-path
                             (and (not (hash-key? (reader-session-tool-contexts session) identity))
                                  (let loop ((roots (.ref source-tree 'package-roots)))
                                    (and (pair? roots)
                                         (or (module-build-source-path context (car roots))
                                             (loop (cdr roots)))))))))
                  (owner (and selected-path ((.ref source-tree 'locate-owner) selected-path))))

             ;; Symbol and exact source-path imports share the same
             ;; observed compiler-context and currentness boundary.
             (cond
              ((hash-key? (reader-session-tool-contexts session) identity) (tool-context context reload?))
              (owner
               (record-owner! owner)
               ;; Selection owns helpers as well as role files. Installed
               ;; native metadata may locate them, but cannot replace the
               ;; selected source value with a stale compiled initializer.
               (source-context selected-path reload?))
              (else
               (let (source
                     (and owned-path
                      (or (and package-root (module-build-source-path context package-root))
                         ;; A nested native package does not exhaust the
                         ;; source Context's already admitted kernel. This
                         ;; is declared authority, not an ancestor search or
                         ;; permission to rebuild installed prerequisites.
                         (and kernel-root (not (equal? kernel-root package-root))
                              (module-build-source-path context kernel-root))
                         (let (kernel (and source-tree
                                           ((.ref source-tree 'package-kernel) owned-path)))
                           (and kernel (not (equal? kernel package-root))
                                (not (equal? kernel kernel-root))
                                (module-build-source-path context kernel))))))
                 (if source (source-context source reload?) context))))))))
       (def (resolve-values/in-context path names role?)
         (using ((path : :string) (names : :list) (role? : :boolean))
           (reader-current! session 'role-entry)
         (def created? (not (file-exists? directory)))
         (dynamic-wind
           (lambda () (when created? (create-directory directory)))
           (lambda ()
             (with-reader-evaluation
               (lambda ()
                 (parameterize ((current-expander-context (make-top-context))
                                (current-configuration-input-observer record-data!)
                                (current-expander-module-import publication-import))
                   ;; Use the SAME confined context and source-input registry as
                   ;; eager publication. Symbol imports must not create a second
                   ;; public copy of an already admitted private role or kernel.
                   (def context (source-context path #f))
                   ;; The runtime context owns its initializer promise. Reuse it
                   ;; after wrapper cleanup without resolving a deleted file.
                   (eval-module context)
                   (hash-put! (reader-session-kernel-data session) context
                     (filter (lambda (input)
                               (and (.slot? input 'kind) (eq? (.ref input 'kind) 'data))) input-values))
                   (def value
                     (parameterize ((current-expander-context context))
                       (module-role-values names)))
                   (when role?
                     (hash-put! (reader-session-dependencies session) interface-path (publication-inputs)))
                   (reader-current! session 'role-return)
                   (release-reader-expansions! completed)
                   value))))
           (lambda () (when created? (remove-reader-tree directory))))))
       (def publication-role-preludes (current-yuanxu-role-preludes))
       (def (with-module-sources action)
         ;; Gerbil resolves symbolic imports before the reader's import hook.
         ;; Declared windows supply missing source for both publication and
         ;; deferred role reads while preserving the prerequisite order and
         ;; the owning selection epoch's collected role-preludes.
         (using (action : :procedure)
           (parameterize ((current-yuanxu-role-preludes publication-role-preludes))
             (if source-tree
               (call-with-build-source-fallbacks (.ref source-tree 'package-roots) action)
               (action)))))
       (def (resolve-values path names (role? #t))
         (using ((path : :string) (names : :list) (role? : :boolean))
           (with-module-sources (lambda () (resolve-values/in-context path names role?)))))
       (def (resolve-role role names)
         (using ((role : :symbol) (names : :list))
           (resolve-values (path-expand (string-append (symbol->string role) ".ss") root) names)))
       (def (resolve-feature name)
         (using (name : :symbol)
           (def path
           (yuanxu-module-source-collection-optional-entrypoint
             root (.ref prepared 'identity) name
             (list "features" (symbol->string name) "interface.ss") module-source-type))
         (unless path (error "missing selected Feature interface" interface-path name))
         (unless (module-feature-interface? path (call-with-input-string (module-source-read path) read-all))
           (error "selected Feature interface requires one .def Feature declaration" interface-path name))
         (unless feature-inputs (set! feature-inputs (make-hash-table)))
         (dynamic-wind
           (lambda () (set! reading-feature? #t))
           (lambda () (.ref (resolve-values path '(Feature) #f) 'Feature))
           (lambda () (set! reading-feature? #f)))))
       (def (read-interface)
        (dynamic-wind
        (lambda () (create-directory directory))
        (lambda ()
          (for-each
            (lambda (path)
              ;; The runtime import hook below already resolves a retained
              ;; role context and projects its CURRENT dependency registry.
              ;; Do not parse/write an unused wrapper for that same context.
              (unless (hash-key? (reader-session-kernel-contexts session) (path-normalize path))
                (source-wrapper (path-normalize path) root)))
            (if deferred-roles '() (.ref prepared 'role-sources)))
          (reader-enroll-candidate! session (.ref prepared 'admit-current) prepared)
          (parameterize ((current-module-source-phase 'declaration-inputs)) (reader-current! session))
          (let (wrapper (module-source-measure-operation 'reader-wrapper-write
                           (lambda ()
                             (write-wrapper interface-path
                               (reader-body (.ref prepared 'reader-forms))
                               (.ref prepared 'compiler-identity)))))
            (with-reader-evaluation
              (lambda ()
                (parameterize
                    ((current-configuration-input-observer record-data!)
                     (current-expander-context (make-top-context))
                     (current-module-build-resolver
                       (if build-role (lambda () (module-build-role-spec build-role)) resolve-build!))
                     (current-module-role-resolver resolve-role)
                     (current-expander-module-import
                      publication-import))
                  ;; Native import expansion records the complete confined
                  ;; private closure without evaluating its runtime role values.
                  ;; Public-only delayed roles retain their existing cold path.
                  (for-each (lambda (path) (source-context path #f))
                            (.ref prepared 'deferred-import-sources))
                  (set! interface-wrapper (path-normalize wrapper))
                  (observe-reader-work 'reader-interface-start 'reader-interface-end
                    (lambda () (eval-syntax `(import ,wrapper))))
                  (let (value (if delivered (wrapper-delivery-value delivered)
                                  (eval-syntax (.ref prepared 'binding))))
                    (set! delivered #f)
                    (parameterize ((current-module-source-phase 'declaration-after)) (reader-current! session))
                    (def with-features
                      (if (.ref prepared 'named-features?)
                        (.+ value (.o feature-reader: resolve-feature))
                        value))
                    (def publication
                      (if role-kind
                        (.+ with-features (.o __std-make-spec:
                                             (begin
                                               (unless (current-module-build-phase?)
                                                 (error "Module Make spec is available only in the build phase"))
                                               (make-spec))))
                        with-features))
                    (def owners (reverse owner-order))
                    (hash-put! (reader-session-dependencies session) (cons 'import-owners interface-path) owners)
                    (def result (if consume (consume source-value publication owners) publication))
                    ;; A deferred Build resolver shares this outer interpreter
                    ;; frame. Do not retain the completed candidate's support
                    ;; tables and producer continuation through that resolver.
                    (set! consume #f)
                    (set! (reader-session-evaluated-interface-bindings session)
                      (+ (reader-session-evaluated-interface-bindings session) (release-reader-expansions! completed)))
                    (when (current-module-source-observer)
                      ;; Geometric, cache-free attribution of actual Gerbil roots.
                      ;; Inspect only existing tables/code pointers; do not walk
                      ;; binding values, force promises or clear compiler state.
                      (let (count (reader-session-publication-prepared-count session))
                        (when (and (> count 0) (= (bitwise-and count (- count 1)) 0))
                          (let ((bindings 0) (bodies 0))
                            (hash-for-each
                              (lambda (_path context)
                                (set! bindings (+ bindings (hash-length (expander-context-table context))))
                                (when (module-context-code context) (set! bodies (+ bodies 1))))
                              (reader-session-kernel-contexts session))
                            ((current-module-source-observer)
                              (list 'reader-binding-roots
                                (cons 'publications count)
                                (cons 'private-bindings bindings)
                                (cons 'evaluated-interface-bindings (reader-session-evaluated-interface-bindings session))
                                (cons 'private-code-bodies bodies)) 1))))
                      ;; Counts describe this reader's actual retention roots;
                      ;; observers never receive the context/syntax objects.
                      ((current-module-source-observer)
                        (list 'reader-retention
                          (cons 'tools (hash-length (reader-session-compiler-contexts session)))
                          (cons 'private-contexts (hash-length (reader-session-kernel-contexts session)))
                          (cons 'transfer-initializers (hash-length (reader-session-kernel-initializers session)))
                          ;; No per-root transitive topology copies are retained.
                          (cons 'dependency-closures 0)
                          (cons 'dependency-contexts 0)
                          (cons 'prepared-publications (reader-session-publication-prepared-count session))
                          (cons 'prepared-public-dependencies (reader-session-public-prepared-count session))
                          (cons 'source-objects (reader-session-kernel-source-count session))
                          (cons 'source-guards (reader-session-guard-count session))) 1)
                      ((current-module-source-observer)
                        (list 'publication-end interface-path) 1))
                    ;; Include the already prepared roles as well as private
                    ;; dependencies. Build projection must not allocate a second
                    ;; header/guard object for the very same observed source.
                    (hash-put! (reader-session-dependencies session) interface-path (publication-inputs))
                    result))))))
        (lambda ()
          ;; Gerbil indexes the temporary Interface by both path and ID.
          ;; Native delivery already returned the value for a closed wrapper.
          ;; Retire that expansion's own aliases along with its temporary file.
          (when (and delivered-interface? interface-context)
            (for-each
              (lambda (key)
                (when (eq? (hash-get __module-registry key) interface-context)
                  (hash-remove! __module-registry key)))
              (list interface-wrapper (expander-context-id interface-context))))
          (set! delivered #f)
          (set! interface-context #f)
          (set! interface-wrapper #f)
          (remove-reader-tree directory))))
       (with-module-sources read-interface)))))
