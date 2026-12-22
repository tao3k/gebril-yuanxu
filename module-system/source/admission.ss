;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Shared source-role and publication admission. No expansion or activation.
(import (only-in :clan/poo/type Record Type element? validate)
        (only-in :gerbil/expander core-read-module/sexp)
        (runtime: :clan/poo/object)
        (only-in :clan/poo/object/slot-observation
                 call-with-slot-read-observer slot-read-receiver slot-read-key without-observation)
        (only-in :clan/poo/object/read-projection owned-read-function-scope?)
        (only-in :tao3k/yuanxu/module-system/source/role-forms yuanxu-module-allowed-entrypoint-roles
                 yuanxu-module-required-role-files module-role-file)
        (only-in :std/list/list any)
        (only-in :tao3k/yuanxu/types/contracts yuanxu-contract-admit yuanxu-validation-evidence-accepted?)
        :tao3k/yuanxu/module-system/source/observations
        :tao3k/yuanxu/module-system/source/objects
        :tao3k/yuanxu/module-system/source/publication
        (only-in :tao3k/yuanxu/module-system/source/interface yuanxu-module-interface)
        (only-in :tao3k/yuanxu/module-system/authoring/import-policy
                 SourceInspectionPolicy. yuanxu-module-owner-import-datum-observations)
        (only-in :tao3k/yuanxu/module-system/authoring/admission
                 call-with-module-authoring-read-scope
                 yuanxu-module-authoring-role
                 yuanxu-module-authoring-source-admit)
        (only-in :tao3k/yuanxu/module-system/authoring/form-classes
                 yuanxu-role-form-class-mode yuanxu-role-form-diagnostics
                 yuanxu-role-file-diagnostics)
        (only-in :tao3k/yuanxu/module-system/authoring/roles make-default-module-authoring-profile
                 ModuleAuthoringProfileContract))
(export yuanxu-module-required-role-files yuanxu-module-allowed-entrypoint-roles
        yuanxu-module-style-policy-prototype yuanxu-default-module-style-policy
        module-source-type module-source-read module-source-name? module-source-admit-current!
        module-source-expected-bytes module-source-text-current?
        module-compiler-interface-source
        call-with-module-source-read-cache call-with-module-source-fresh-reads
        call-with-module-source-callback module-source-window-preserved?
        call-with-collected-module-sources
        module-source-observe current-module-source-observer current-module-source-phase
        current-module-process-trace-budget
        call-with-module-source-operation-measurement module-source-measure-operation module-source-measure-replay
        module-source-checked-operation module-source-operation-procedure
        module-source-operation-resume module-source-object-policy
        admit-module-value! admit-module-publication! admit-module-configuration! module-source-style-policy-current?
        module-source-publication-policy)

(def (yuanxu-module-role-reference? datum module-name role)
  (using (role : :string)
    (let ((leaf (string-append role ".ss"))
        (relative (string-append "./" role))
        (suffix (string-append "/" (if (symbol? module-name) (symbol->string module-name) module-name) "/" role)))
    (if (cond
         ((symbol? datum)
          (let (reference (symbol->string datum))
            (or (string=? reference relative)
                (string-suffix? suffix reference))))
         ((string? datum)
          (or (string=? datum leaf) (string-suffix? suffix datum)))
         ((pair? datum)
          (or (yuanxu-module-role-reference? (car datum) module-name role)
              (yuanxu-module-role-reference? (cdr datum) module-name role)))
         ((vector? datum)
          (yuanxu-module-role-reference? (vector->list datum) module-name role))
         (else #f))
      #t #f))))

(def (yuanxu-module-top-form-references-role? datums head module-name role)
  (using ((datums : :list) (head : :symbol) (role : :string))
    (if (any (lambda (form)
             (and (pair? form)
                  (eq? (car form) head)
                  (yuanxu-module-role-reference?
                   (cdr form) module-name role)))
           datums)
    #t #f)))

;; A library reference to this Module's own role ends with its parent
;; directory and name, for example "profiles/sandbox/interface". The bare Module
;; name is not enough: a Profile named sandbox may import the unrelated
;; modules/sandbox/interface without reversing any role dependency.
(def (yuanxu-module-qualified-name module-name module-root)
  (let* ((root (path-strip-trailing-directory-separator module-root))
         (parent (path-strip-directory
                  (path-strip-trailing-directory-separator (path-directory root)))))
    (string-append parent "/"
                   (if (symbol? module-name) (symbol->string module-name) module-name))))

(def (yuanxu-module-dependency-direction-validate! module-name module-root read-datums)
  (using ((module-root : :string) (read-datums : :procedure))
    (let ((qualified-name (yuanxu-module-qualified-name module-name module-root))
          (layers '((types objects func config interface build)
                  (func objects config interface build)
                  (objects config interface build)
                  (config interface build)
                  (interface build))))
    (for-each
     (lambda (layer)
       (let* ((source-role (car layer))
              (path (path-expand
                     (string-append (symbol->string source-role) ".ss")
                     module-root)))
         (when (read-datums path)
           (let (datums (read-datums path))
             (for-each
              (lambda (forbidden-role)
                (when (yuanxu-module-top-form-references-role?
                       datums 'import qualified-name
                       (symbol->string forbidden-role))
                  (error "YUANXU-MODULE-E007 reversed module role dependency"
                         module-name source-role forbidden-role)))
              (cdr layer))))))
     layers))))

;;; The loader applies the Interface-owned authoring Profile to each stable
;;; role before exposing any entrypoint.  Admission reads inert datums only;
;;; it neither expands nor evaluates module source.
(def (read-authoring-interface policy)
  (using (policy :~ object?)
    (def reads '())
  (def value
    (call-with-slot-read-observer
      (lambda (read)
        (when (and (eq? (slot-read-receiver read) policy)
                   (eq? (slot-read-key read) '%authoring-interface))
          (set! reads (cons read reads))))
      (lambda () (.ref policy '%authoring-interface))))
  (values value (reverse reads))))

(def (make-authoring-interface-checkpoint policy)
  (using (policy :~ object?)
    (defvalues (_value roots) (read-authoring-interface policy))
  (lambda (observed)
    (and (pair? roots) (null? (cdr roots)) (eq? observed (car roots))
         (begin
           (module-source-measure-operation 'source-authoring-profile-checkpoint
             (lambda () (call-with-current-slot-reads roots void)))
           #t)))))

(def (admit-authoring-interface policy)
  (using (policy :~ object?)
    (defvalues (value reads) (read-authoring-interface policy))
  (unless (pair? reads) (error "unissued source authoring Interface"))
  ;; Retain a spine for POO's existing topology lookup. The actual Profile
  ;; read above still delivers the original token in every invocation.
  (def checkpoint
    (and (null? (cdr reads)) (owned-read-function-scope?)
         (object-construction-current?)
         ;; The real getter ran before this lookup and may have opened the policy.
         (module-source-style-policy-current?)
         (without-observation
           (lambda () (.ref policy '%authoring-interface-checkpoint)))))
  (unless (and checkpoint (module-source-style-policy-current?) (checkpoint (car reads)))
    (call-with-current-slot-reads reads void))
  value))

(def (yuanxu-module-role-form-validate! interface module-name role path datums)
  ;; report mode keeps placement as evidence; enforce mode refuses it.
  (let (role-object (yuanxu-module-authoring-role interface role))
    (when (eq? (yuanxu-role-form-class-mode role-object) 'enforce)
      (let (diagnostics (yuanxu-role-form-diagnostics interface role-object datums))
        (unless (null? diagnostics)
          (error "YUANXU-MODULE-E010 role contains forms outside its responsibility"
                 module-name role path (car diagnostics)))))))

(def (yuanxu-module-role-file-validate! interface module-name module-root)
  (let (func-role (yuanxu-module-authoring-role interface 'func))
    (when (eq? (yuanxu-role-form-class-mode func-role) 'enforce)
      (let (diagnostics
            (yuanxu-role-file-diagnostics interface func-role
              (lambda (file) (and (module-source-type (path-expand file module-root)) #t))))
        (unless (null? diagnostics)
          (error "YUANXU-MODULE-E011 function role file name is not canonical"
                 module-name module-root (car diagnostics)))))))

(def (yuanxu-module-role-authoring-validate! policy module-name module-root reader read-datums)
  ;; Interface creation validates the authoring Profile and its child roles.
  ;; Their temporary evidence belongs to the SAME region as datum dispatch.
  (using ((policy :~ object?) (module-root : :string) (reader : :procedure) (read-datums : :procedure))
    (call-with-module-authoring-read-scope
    (lambda ()
      (let* ((prototype
               (module-source-measure-operation 'source-authoring-profile
                 (lambda ()
                   (if (and (eq? policy yuanxu-default-module-style-policy)
                            (module-source-style-policy-current?))
                     (admit-authoring-interface policy)
                     ;; Custom policies keep their constructor and Type calls.
                     (yuanxu-module-interface "source-policy" (Record) '()
                       authoring: (.ref policy 'authoring))))))
             (interface
              (.cc prototype
                'id (if (symbol? module-name) (symbol->string module-name) module-name)
                'metadata (list (cons 'module-root module-root)))))
        (for-each
          (lambda (role)
            (def path (path-expand (module-role-file role) module-root))
            (defvalues (accepted? diagnostic)
              (module-source-measure-operation 'source-authoring-role
                (lambda ()
                  (yuanxu-module-authoring-source-admit
                    interface role (read-datums path)))))
            (unless accepted?
              (error "YUANXU-MODULE-E009 role violates Interface authoring Contract"
                     module-name role path diagnostic))
            (yuanxu-module-role-form-validate!
              interface module-name role path (read-datums path)))
          (filter
            (lambda (role)
              (reader (path-expand (module-role-file role) module-root) #f))
            yuanxu-module-allowed-entrypoint-roles))
        (yuanxu-module-role-file-validate! interface module-name module-root))))))


(def (yuanxu-module-source-admit! policy module-name module-root reader)
  (using ((policy :~ object?) (module-root : :string) (reader : :procedure))
    (unless (eq? (module-source-type module-root) 'directory)
    (error "module source must be a directory" module-name module-root))
  (when (file-exists? (path-expand "init.ss" module-root))
    (error "YUANXU-MODULE-E005 init.ss belongs to the selection root" module-name))
  ;; Read each selected role once. The caller may record these exact bytes in
  ;; its generation; all checks consume the same inert source snapshot.
  (let ((texts (make-hash-table)) (parsed (make-hash-table)))
    (for-each
     (lambda (role)
       (let* ((file (module-role-file role))
              (path (path-expand file module-root))
              (required? (member file yuanxu-module-required-role-files)))
         (def kind (and (not required?) (module-source-type path)))
         (when (or required? kind)
           (unless (eq? (if (or required? (current-module-source-observer))
                          (module-source-type path) kind) 'regular)
             (error "module role must be a regular file" module-name role path))
           (let* ((text (module-source-measure-operation 'source-role-open
                          (lambda () (reader path))))
                  (datums (module-source-measure-operation 'source-parse
                            (lambda () (call-with-input-string text read-all)))))
             (observe-source 'role-parses)
             (unless (pair? datums)
               (error "module role cannot be empty" module-name role path))
             (hash-put! texts path text)
             (hash-put! parsed path datums)))))
     yuanxu-module-allowed-entrypoint-roles)
    (def (read-role path (required? #t))
      (using (path : :string)
        (if (hash-key? texts path) (hash-ref texts path)
        (if required? (error "source role was not admitted" path) #f))))
    (def (read-datums path) (using (path : :string)
        (hash-get parsed path)))
    ;; One private parse per role/policy invocation. Structural checks and the
    ;; authoring protocol inspect the SAME source datums. Discard this snapshot
    ;; after the call; re-read/reparse and re-dispatch on the next invocation.
    (module-source-measure-operation 'source-direction
      (lambda () (yuanxu-module-dependency-direction-validate!
        (path-strip-directory (path-strip-trailing-directory-separator module-root)) module-root read-datums)))
    (module-source-measure-operation 'source-import-policy
      (lambda () (hash-for-each
     (lambda (path text)
       (for-each
        (lambda (datum)
          (let (findings (yuanxu-module-owner-import-datum-observations
                           (string->symbol path) datum (.ref policy 'source-policy)))
            (when (pair? findings)
              (error "YUANXU-MODULE-E008 module owner imports aggregate facade"
                     module-name path (car findings)))))
        (read-datums path))) texts)))
    (module-source-measure-operation 'source-authoring
      (lambda () (yuanxu-module-role-authoring-validate!
        policy module-name module-root read-role read-datums))))
  module-root))

(def yuanxu-module-style-policy-prototype
  (.o (module-style-policy? #t)
      ;; Keep raw construction separate from the checked Interface value below.
      ;; Derived policy receivers still get their own Profile/defaults.
      (authoring (make-default-module-authoring-profile))
      ;; Normalize the policy-owned Profile through the public constructor once
      ;; per runtime receiver. Owners derive only their id/location. Every datum
      ;; still goes through fresh typed Generic analysis below; no accepted source or
      ;; obligation result is cached. Runtime reads retain the constructor's
      ;; complete Type/metadata support, including inherited-policy invalidation.
      (%authoring-interface
        (let* ((value (yuanxu-module-interface "source-policy" (Record) '() authoring: authoring))
               (profile (.ref value 'authoring))
               (fields (.ref ModuleAuthoringProfileContract 'responsibilities)))
          ;; Bind the checked OUTPUT as well as the constructor's input reads.
          ;; Runtime names/preparation records reject later mutations of a
          ;; normalized receiver. Use the actual Contract's declared fields;
          ;; do not inspect unrelated optional extension values.
          (.all-slots profile)
          (for-each
            (lambda (name)
              (let (child (.ref profile name))
                (when (object? child) (.all-slots child))))
            (.all-slots fields))
          value))
      source-policy: SourceInspectionPolicy.
      validate: yuanxu-module-source-admit!))
(def yuanxu-default-module-style-policy
  (.o (:: policy yuanxu-module-style-policy-prototype)
      (%authoring-interface-checkpoint (make-authoring-interface-checkpoint policy))))

;; Capture the maintained policy BEFORE exposing it for extension. Include its
;; actual Profile children; changing a role need not edit the containing slot.
(def (module-source-style-policy-support)
  (let* ((policy yuanxu-default-module-style-policy)
         (profile (.ref policy 'authoring)))
    (append (list policy profile (.ref policy 'source-policy))
        (filter object?
          (map (cut .ref profile <>) '(executor types objects func syntax config interface build))))))
(def default-style-policy-current
  (module-source-object-policy (module-source-style-policy-support)))
(def (module-source-style-policy-current?) => :boolean
  (if (default-style-policy-current) #t #f))
(def default-publication-policy-roots
  (cons ModulePublicationContract (module-source-style-policy-support)))
(def default-publication-policy-current
  (module-source-object-policy default-publication-policy-roots reject-protocols?: #f))
(def (module-source-publication-policy)
  ;; Snapshot the actual policy/Contract references before role execution.
  ;; Runtime initializer scratch reads are not admission requirements.
  (def roots (cons ModulePublicationContract (module-source-style-policy-support)))
  ;; Keep the actual getters and their read delivery. Only share the revision
  ;; footprint when those getters returned the exact maintained receivers.
  ;; A later check still compares revisions even after an independent effect.
  (if (and (not (current-module-source-observer)) (owned-read-function-scope?)
           (equal? (length roots) (length default-publication-policy-roots))
           (andmap eq? roots default-publication-policy-roots)
           (default-publication-policy-current))
    default-publication-policy-current
    (module-source-object-policy roots reject-protocols?: #f)))


;; Resolve an existing declaration path. Missing associations are programmer
;; errors and must not turn into a permissive user configuration Type.
(def (configuration-path scope path owner)
  (using (path : :list)
    (let loop ((value scope) (remaining path))
    (if (null? remaining) value
      (begin
        (unless (and (object? value) (.slot? value (car remaining)))
          (error "module configuration Contract path is missing" owner path))
        (loop (.ref value (car remaining)) (cdr remaining)))))))

;; A public config is checked against its declared Type before scope admission.
;; core.admissions owns the association. Type validation owns recursive
;; wrapping and closed-field rules; an internal config slot alone is no grant.
;; Check only final linked receivers, not incomplete source-role fragments.
(def (admit-module-configuration! scope (core :~ object?) owner context)
  (unless (and (object? scope) (.slot? scope 'config))
    (error "module configuration value is missing" owner))
  (let* ((declarations (if (.slot? core 'admissions) (.ref core 'admissions) (.o)))
         (paths
           (filter-map
             (lambda (name)
               (let (entry (.ref declarations name))
                 (and (equal? (.ref entry 'export-path) '(config))
                      (.ref entry 'contract-path))))
             (.all-slots declarations))))
    (unless (pair? paths)
      (error "module configuration declaration is missing" owner))
    (when (pair? (cdr paths))
      (error "multiple module configuration Contract declarations" owner))
    (let* ((descriptor (configuration-path scope (car paths) owner))
           (_type (unless (element? Type descriptor)
                    (error "module configuration declaration is not a Type" owner descriptor)))
           (candidate (.ref scope 'config))
           (checked
             (if (.slot? descriptor '.admit)
               (begin
                 (unless (procedure? (.ref descriptor '.admit))
                   (error "module configuration admission is not a procedure" owner))
                 (let (evidence (yuanxu-contract-admit descriptor candidate context))
                   (unless (yuanxu-validation-evidence-accepted? evidence)
                     (error "module configuration admission refused" owner
                            (.ref descriptor 'identity) (.ref evidence 'diagnostics) evidence))
                   (.ref evidence 'candidate)))
               (validate descriptor candidate))))
      (if (eq? candidate checked) scope (.cc scope 'config checked)))))
(def (admit-module-publication! source (expected-id : :symbol) publication context-value)
  (unless (module-source-measure-operation 'source-ref-admission
            (lambda () (yuanxu-module-source-ref? source)))
    (error "module publication requires a SourceRef" expected-id source))
  (let* ((evidence (admit-module-value! ModulePublicationContract publication context-value))
         ;; The public value Contract may return a different checked receiver.
         ;; Owner checks must describe THAT subject, not the pre-check input.
         (checked (.ref evidence 'candidate))
         (metadata (yuanxu-module-source-ref-metadata source))
         (owner (assq 'module-id metadata))
         (declaration (assq 'declaration-id metadata)))
    ;; A relative declaration label is never an alias certificate. Bind the
    ;; complete key to Gerbil's actual source identity before admitting it.
    (when declaration
      (unless (eq? (yuanxu-module-source-ref-kind source) 'local)
        (error "root-qualified publication requires a local native source" expected-id))
      (let-values (((_prelude source-id _namespace _body)
                     (module-source-measure-operation 'source-gerbil-owner-read
                       (lambda () (core-read-module/sexp (yuanxu-module-source-ref-value source))))))
        (unless (eq? expected-id source-id)
          (error "root-qualified publication differs from native source identity" expected-id source-id))))
    (unless (and (or (not declaration) owner)
                 (eq? (if declaration (cdr declaration) expected-id) (.ref checked 'identity))
                 (or (not owner) (eq? expected-id (cdr owner))))
      (error "publication source owner mismatch" expected-id source))
    evidence))
