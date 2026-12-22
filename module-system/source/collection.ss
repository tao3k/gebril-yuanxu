;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Boundary: admitted source collections for maintained, contributor,
;;; and user module trees. Selection declarations remain separate POO values.

(import (runtime: :clan/poo/object)
        (only-in :std/list/list every)
        :tao3k/yuanxu/module-system/loader/load-path
        :tao3k/yuanxu/module-system/source/admission
        :tao3k/yuanxu/module-system/source/objects)

(export yuanxu-module-source-collection-prototype
        make-yuanxu-module-source-collection
        yuanxu-module-source-collection?
        yuanxu-module-source-collection-identity
        yuanxu-module-source-collection-owner
        yuanxu-module-source-collection-source-root
        yuanxu-module-source-collection-modules-directory
        yuanxu-module-source-collection-modules-root
        yuanxu-module-source-collection-locate
        yuanxu-module-style-policy-prototype
        yuanxu-default-module-style-policy
        yuanxu-module-required-role-files
        yuanxu-module-allowed-entrypoint-roles
        yuanxu-module-source-collection-validate!
        yuanxu-module-source-collection-interfaces
        yuanxu-module-source-collection-role-entrypoints
        yuanxu-module-source-collection-optional-entrypoint
        yuanxu-module-load-path-prototype
        make-yuanxu-module-load-path
        extend-yuanxu-module-load-path
        yuanxu-module-load-path?
        yuanxu-module-load-path-identity
        yuanxu-module-load-path-collections
        yuanxu-module-load-path-locate
        make-yuanxu-contribution-module-source
        make-yuanxu-contribution-root-module-source
        make-yuanxu-user-interface-module-source
        make-yuanxu-user-interface-module-load-path
)

(def (nonempty-string? value) => :boolean
  (if (and (string? value) (> (string-length value) 0)) #t #f))

;; The directory context supplies its normal observation boundary, so missing
;; components and path kinds remain part of the admitted selection.
(def (yuanxu-module-source-collection-optional-entrypoint (root : :string) owner contributor parts (observe-kind : :procedure))
  (unless (and (pair? parts) (every module-source-name? parts))
    (error "invalid Module entrypoint components" owner contributor parts))
  (let walk ((parent root) (remaining parts))
    (def path (path-expand (car remaining) parent))
    (def kind (observe-kind path))
    (def directory? (pair? (cdr remaining)))
    (and kind
         (begin
           (unless (eq? kind (if directory? 'directory 'regular))
             (error "invalid Module entrypoint path" owner contributor path))
           (if directory? (walk path (cdr remaining)) path)))))

(def (yuanxu-directory-module-source-collection? value) => :boolean
  (if (and (yuanxu-module-source-collection? value)
           (every (lambda (slot) (.slot? value slot))
                  '(owner source-root modules-directory style-policy excluded-directories))
           (symbol? (.ref value 'owner))
           (nonempty-string? (.ref value 'source-root))
           (nonempty-string? (.ref value 'modules-directory))
           (object? (.ref value 'style-policy))
           (.slot? (.ref value 'style-policy) 'validate)
           (procedure? (.ref (.ref value 'style-policy) 'validate))
           (list? (.ref value 'excluded-directories))
           (every module-source-name? (.ref value 'excluded-directories))
           (procedure? (.ref value 'locate)))
    #t #f))

(def (yuanxu-module-source-collection-owner (collection :~ object?))
  (.ref collection 'owner))

(def (yuanxu-module-source-collection-source-root (collection :~ object?))
  (.ref collection 'source-root))

(def (yuanxu-module-source-collection-modules-directory (collection :~ object?))
  (.ref collection 'modules-directory))

(def (yuanxu-module-source-collection-modules-root (collection :~ object?))
  (let ((source-root
         (yuanxu-module-source-collection-source-root collection))
        (modules-directory
         (yuanxu-module-source-collection-modules-directory collection)))
    (if (string=? source-root ".")
      modules-directory
      (path-expand modules-directory source-root))))

(def (yuanxu-module-source-entrypoint collection module-key module-root entrypoint-role)
  (using ((collection :~ object?) (module-key : :pair) (module-root : :string) (entrypoint-role : :symbol))
    (let* ((module-root (path-normalize module-root))
         (entrypoint
          (path-expand (string-append (symbol->string entrypoint-role) ".ss")
                       module-root)))
    (make-yuanxu-module-source-ref
     'local entrypoint
     (list (cons 'kind 'module-tree)
           (cons 'module-key module-key)
           (cons 'module-id (string->symbol
                            (string-append (symbol->string (car module-key)) "/"
                                           (symbol->string (cdr module-key)))))
           (cons 'source-collection
                 (yuanxu-module-source-collection-identity collection))
           (cons 'source-owner
                 (yuanxu-module-source-collection-owner collection))
           (cons 'module-layout 'yuanxu-module-v1)
           (cons 'required-roles yuanxu-module-required-role-files)
           (cons 'module-tree-root module-root)
           (cons 'entrypoint entrypoint)
           (cons 'entrypoint-role entrypoint-role))))))

;;; Categories stay in module identity. Directory collections use the
;;; flat <modules-root>/<module-name> repository convention.
(def (module-source-key-valid! module-key)
  (unless (and (pair? module-key) (symbol? (car module-key)) (symbol? (cdr module-key))
               (module-source-name? (symbol->string (car module-key)))
               (module-source-name? (symbol->string (cdr module-key))))
    (error "invalid source collection module key" module-key)))
(def (yuanxu-module-source-collection-default-locate collection module-key entrypoint-roles)
  (using ((collection :~ object?) (entrypoint-roles : :list))
    (module-source-key-valid! module-key)
  (let (module-name (cdr module-key))
    (if (eq? module-name
             (yuanxu-module-source-collection-identity collection))
      (yuanxu-module-source-collection-role-entrypoints
       collection 'interface)
      (let* ((module-root
              (path-expand
               (symbol->string module-name)
               (yuanxu-module-source-collection-modules-root collection))))
        (if (and (not (member (symbol->string module-name)
                             (.ref collection 'excluded-directories)))
                 (module-source-type module-root))
          (begin
            ((.ref (.ref collection 'style-policy) 'validate)
             (.ref collection 'style-policy) module-name module-root module-source-read)
            (map (lambda (entrypoint-role)
                 (yuanxu-module-source-entrypoint
                  collection module-key module-root entrypoint-role))
               entrypoint-roles))
          '()))))))

(def (yuanxu-module-source-collection-directory-names collection)
  (using (collection :~ object?)
    (let (modules-root
        (yuanxu-module-source-collection-modules-root collection))
    ;; Enumeration is a demand on this declared directory, not an optional
    ;; search probe. Runtime directory-files rejects missing/non-directory roots.
    (let (module-names
          (filter
           (lambda (name)
             (and (not (member name (.ref collection 'excluded-directories)))
                  (eq? (module-source-type (path-expand name modules-root)) 'directory)))
           (list-sort string<? (directory-files modules-root))))
      module-names))))

(def (yuanxu-module-source-collection-validate-directory-names! collection module-names)
  (using ((collection :~ object?) (module-names : :list))
    (let (modules-root
        (yuanxu-module-source-collection-modules-root collection))
    (for-each
     (lambda (module-name)
       (let ((module-root (path-expand module-name modules-root)))
         ((.ref (.ref collection 'style-policy) 'validate)
          (.ref collection 'style-policy) module-name module-root module-source-read)))
     module-names))
  collection))

(def (yuanxu-module-entrypoint-role-valid! entrypoint-role)
  (unless (memq entrypoint-role yuanxu-module-allowed-entrypoint-roles)
    (error "YUANXU-MODULE-E002 unsupported module entrypoint role"
           entrypoint-role yuanxu-module-allowed-entrypoint-roles))
  entrypoint-role)

(def (yuanxu-module-source-collection-validate! (collection :~ object?))
  (yuanxu-module-source-collection-validate-directory-names!
   collection
   (yuanxu-module-source-collection-directory-names collection)))

(def (yuanxu-module-source-collection-role-entrypoints collection
                                                         entrypoint-role)
  (unless (yuanxu-directory-module-source-collection? collection)
    (error "YUANXU-MODULE-E003 invalid module source collection" collection))
  (yuanxu-module-entrypoint-role-valid! entrypoint-role)
  (let* ((modules-root
          (yuanxu-module-source-collection-modules-root collection))
         (module-names
          (yuanxu-module-source-collection-directory-names collection)))
    (yuanxu-module-source-collection-validate-directory-names!
     collection module-names)
    (map
     (lambda (name)
       (let* ((module-root (path-expand name modules-root))
              (entrypoint
               (path-expand (string-append (symbol->string entrypoint-role) ".ss")
                            module-root)))
         (unless (file-exists? entrypoint)
           (error "YUANXU-MODULE-E004 requested optional role is absent"
                  name entrypoint-role))
         (yuanxu-module-source-entrypoint
          collection
          (cons 'custom (string->symbol name))
          module-root
          entrypoint-role)))
     module-names)))

(def (make-yuanxu-module-source-collection identity-value owner-value
                                              source-root-value
                                              modules-directory-value
                                              style-policy: (style-policy-value yuanxu-default-module-style-policy))
  (let (collection
        (.o (:: @ yuanxu-module-source-collection-prototype)
            (identity identity-value)
            (owner owner-value)
            (source-root source-root-value)
            (modules-directory modules-directory-value)
            (style-policy style-policy-value)
            (excluded-directories '())
            (locate yuanxu-module-source-collection-default-locate)))
    (unless (yuanxu-directory-module-source-collection? collection)
      (error "invalid Yuanxu module source collection" collection))
    collection))

;;; Repository paths are explicit inputs; no contributor registry is consulted.
(def (make-yuanxu-contribution-module-source identity-value source-root-value
                                               style-policy: (style-policy-value yuanxu-default-module-style-policy))
  (make-yuanxu-module-source-collection
   identity-value 'contributor source-root-value "modules"
   style-policy: style-policy-value))

;;; A contribution root is an on-demand projection over checked-out package
;;; directories.  The selected module identity chooses packages/<identity>;
;;; no contributor name, URL, or revision is registered in Scheme.
(def (yuanxu-contribution-root-locate collection module-key entrypoint-roles)
  (using ((collection :~ object?) (entrypoint-roles : :list))
    (module-source-key-valid! module-key)
  (let* ((identity (cdr module-key))
         (source-root
          (path-expand
           (symbol->string identity)
           (yuanxu-module-source-collection-source-root collection)))
         (contribution
          (make-yuanxu-contribution-module-source
           identity source-root style-policy: (.ref collection 'style-policy))))
    (if (module-source-type source-root)
      ;; std/list/list append-map reverses each produced list.  Entrypoint order
      ;; is part of the loader contract, so flatten the bounded role projection
      ;; with runtime map/apply/append and preserve both role and module order.
      (let (entries (apply append
             (map (lambda (entrypoint-role)
                    (yuanxu-module-source-collection-role-entrypoints
                     contribution entrypoint-role))
                  entrypoint-roles)))
        (unless (pair? entries)
          (error "selected contribution package exports no Module entrypoints" identity source-root))
        entries)
      ;; Only absence of the candidate package is an optional search miss.
      ;; A found package owns this lookup; malformed/empty contents must not
      ;; fall through to another collection carrying the same identity.
      '()))))

(def (make-yuanxu-contribution-root-module-source identity-value
                                                     source-root-value
                                                     style-policy: (style-policy-value yuanxu-default-module-style-policy))
  (.o (:: @ yuanxu-module-source-collection-prototype)
      (identity identity-value)
      (owner 'contributor)
      (source-root source-root-value)
      (modules-directory ".")
      (style-policy style-policy-value)
      (locate yuanxu-contribution-root-locate)))

(def (make-yuanxu-user-interface-module-source identity-value
                                                  user-interface-root-value
                                                  style-policy: (style-policy-value yuanxu-default-module-style-policy))
  (make-yuanxu-module-source-collection
   identity-value 'user user-interface-root-value "modules"
   style-policy: style-policy-value))

(def (make-yuanxu-user-interface-module-load-path identity-value
                                                     user-interface-root-value
                                                     (base-load-path :~ object?))
  (make-yuanxu-module-load-path
   identity-value
   (cons
    (make-yuanxu-user-interface-module-source
     identity-value user-interface-root-value)
    (yuanxu-module-load-path-collections base-load-path))))


(def (yuanxu-module-source-collection-interfaces collection)
  (yuanxu-module-source-collection-role-entrypoints collection 'interface))
