;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
;;; Read-only lowering of the bounded init declaration, never eval/import.
(import (runtime: :clan/poo/object)
        (only-in :std/list/list any)
        (only-in :tao3k/yuanxu/module-system/source/role-forms
                 init-name? parse-module-init module-init-export-name module-interface-form?
                 module-feature-declaration?)
        (only-in :tao3k/yuanxu/module-system/selection/objects yuanxu-user-module-selection))
(export module-init-intent module-init-export-name module-interface-tags module-init-source-root
        module-interface-declaration? module-feature-implied-modules)

(def (module-init-source-root (intent :~ object?) (source-path : :string))
  (path-expand (.ref intent 'root) (path-directory source-path)))

;; A filename is not a Module declaration. Native public library facades can
;; also be named interface.ss; they remain ordinary compiler import edges.
(def (module-interface-declaration? (path : :string) (text : :string)) => :boolean
  (def forms (call-with-input-string text read-all))
  (def declaration?
    (any (lambda (form)
           (and (pair? form) (eq? (car form) '.def)
                (not (module-feature-declaration? path form)))) forms))
  ;; Gerbil owns native library definitions and exports. A managed declaration
  ;; still requires the full declaration grammar and cannot fall back to a
  ;; library when a companion form is malformed or computed.
  (when (and declaration? (not (andmap (cut module-interface-form? <> forms) forms)))
    (error "invalid Interface configuration" path))
  ;; Native facades may declare bindings and functions. Standalone effects and
  ;; computed declaration wrappers remain inadmissible at an Interface boundary;
  ;; this preserves the cold unselected-boundary controls. Gerbil checks each
  ;; admitted declaration's internal grammar; this is not a purity proof.
  (unless declaration?
    (unless (and (pair? forms)
                 (andmap (lambda (form)
                           (and (pair? form) (list? form)
                                (or (memq (car form)
                                          '(import export def defvalues defalias defsyntax defrule defrules))
                                    (module-feature-declaration? path form))))
                         forms))
      (error "invalid native Interface facade" path)))
  (if declaration? #t #f))

;; A declaration belongs to its runtime module identity, not its prelude, Git
;; remote or the caller's filesystem spelling. init.ss is a convention, not a
;; restriction on where yuanxu! may declare a directory window.
(def (valid-tags? tags) => :boolean
  (if (and (pair? tags) (list? tags) (andmap init-name? tags)
           (let loop ((remaining tags))
             (or (null? remaining)
                 (and (not (memq (car remaining) (cdr remaining))) (loop (cdr remaining))))))
    #t #f))

;; Return false for an ordinary Gerbil library. Module tags are literal
;; Interface metadata, never a slot getter or an author callback.
(def (module-interface-tags (path : :string) (text : :string))
  (def forms (call-with-input-string text read-all))
  (def declarations
    (filter (lambda (form)
              (and (pair? form) (eq? (car form) '.def)
                   (not (module-feature-declaration? path form)))) forms))
  (if (not (and (pair? declarations)
                (andmap (cut module-interface-form? <> forms) forms)))
    #f
    (begin
      (unless (and (null? (cdr declarations)) (pair? (cdar declarations)))
        (error "invalid profiled Module Interface" path))
      (let ((fields (cddar declarations)) (tags #f))
        (let walk ((tail fields))
          (cond
           ((null? tail)
            (unless tags (error "profiled Module Interface requires literal tags:" path))
            tags)
           ((eq? (car tail) 'tags:)
            (match (cdr tail)
              ([['quote value] . rest]
               (unless (and (not tags) (valid-tags? value))
                 (error "invalid or duplicate Interface tags:" path))
               (set! tags value)
               (walk rest))
              (_ (error "Interface tags: must be a quoted list of symbols" path))))
           ((and (keyword? (car tail)) (pair? (cdr tail))) (walk (cddr tail)))
           (else (walk (cdr tail)))))))))

;; Cold, zero-eval extraction of literal `implied-modules:` from a directory-hosted
;; `features/<name>/interface.ss` file (INV-6: inactive features never load objects.ss).
(def (module-feature-implied-modules (path : :string) (text : :string))
  (def forms (call-with-input-string text read-all))
  (def declarations
    (filter (lambda (form) (module-feature-declaration? path form)) forms))
  (if (not (and (pair? declarations) (null? (cdr declarations)) (pair? (cdar declarations))))
    '()
    (let ((fields (cddar declarations)) (found #f))
      (let walk ((tail fields))
        (cond
         ((null? tail) (or found '()))
         ((eq? (car tail) 'implied-modules:)
          (match (cdr tail)
            ([['quote value] . rest]
             (unless (and (not found) (list? value)
                          (or (null? value) (valid-tags? value)))
               (error "invalid or duplicate Feature implied-modules:" path value))
             (set! found value)
             (walk rest))
            (_ (error "Feature implied-modules: must be a quoted list of module symbols" path))))
         ((and (keyword? (car tail)) (pair? (cdr tail))) (walk (cddr tail)))
         (else (walk (cdr tail))))))))

(def (module-init-intent (forms : :list) source-path)
  (def (decision row)
    (with ([identity group module flags disabled? disable-specified? source-root row-profiles] row)
      (.o identity disabled? disable-specified? source-root
          profiles: row-profiles
          selection: (.+ (yuanxu-user-module-selection group module flags)
                          (.o enabled?: (not disabled?))))))
  (def (intent window)
    (with ([mode root mount profile root-explicit? rows test-dir source-export g-profiles
            [test-independent-dirs require-owner-tests? allow-root-independent-tests? test-layout-declared?]] window)
      (.o mode root mount profile root-explicit? init-source: source-path
          test-dir source-export global-profiles: g-profiles
          test-independent-dirs require-owner-tests? allow-root-independent-tests? test-layout-declared?
          decisions: (map decision rows))))
  (let-values (((windows mounted?) (parse-module-init forms source-path)))
    (def intents (map intent windows))
    (if mounted?
      (.o mode: (if (any (lambda (window) (eq? (.ref window 'mode) 'auto)) intents)
                  'auto 'explicit)
          root: (.ref (car intents) 'root) root-explicit?: #t init-source: source-path
          global-profiles: (foldr append '() (map (cut .ref <> 'global-profiles) intents))
          windows: intents
          decisions: (foldr append '()
                       (map (lambda (window)
                              (def name (.ref window 'mount))
                              (map (lambda (row) (.+ row (.o window: name)))
                                   (.ref window 'decisions))) intents)))
      (car intents))))
