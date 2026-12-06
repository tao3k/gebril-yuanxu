;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
prelude: :gerbil/core

;;; Pure compile-time O(k) short cross-module import syntax.
;;;
;;; Expands strictly at compile time into exact Gerbil `(import ...)` forms
;;; touching only the k explicitly named module/role targets, preserving full
;;; static DAG isolation and std/make dependency tracking with zero runtime
;;; overhead and fail-closed syntax validation.
;;;
;;; Grammar:
;;;   (use-modules :pkg/root
;;;     (mod sym ...)                         ; => (only-in :pkg/root/mod/interface sym ...)
;;;     (mod *)                               ; => :pkg/root/mod/interface
;;;     (mod role: sym ...)                   ; => (only-in :pkg/root/mod/role sym ...)
;;;     (mod role: *)                         ; => :pkg/root/mod/role
;;;     (mod (role1: sym ...) (role2: *)))    ; grouped roles under one module prefix
;;;
;;;   (define-module-importer use-pkg-modules :pkg/root)

(export use-modules define-module-importer)

(begin-syntax
  (def (string-has-whitespace-or-colon? s)
    (let ((n (string-length s)))
      (let loop ((i 0))
        (cond
         ((>= i n) #f)
         ((let ((ch (string-ref s i)))
            (or (char-whitespace? ch) (char=? ch #\:)))
          #t)
         (else (loop (+ i 1)))))))

  (def (split-slash-segments s)
    (let ((n (string-length s)))
      (let loop ((start 0) (i 0) (acc '()))
        (cond
         ((= i n)
          (reverse (cons (substring s start n) acc)))
         ((char=? (string-ref s i) #\/)
          (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
         (else
          (loop start (+ i 1) acc))))))

  (def (valid-path-segments? s)
    (and (> (string-length s) 0)
         (not (char=? (string-ref s 0) #\/))
         (not (char=? (string-ref s (- (string-length s) 1)) #\/))
         (not (string-has-whitespace-or-colon? s))
         (let loop ((segs (split-slash-segments s)))
           (cond
            ((null? segs) #t)
            ((let ((seg (car segs)))
               (or (= (string-length seg) 0)
                   (string=? seg ".")
                   (string=? seg "..")))
             #f)
            (else (loop (cdr segs)))))))

  (def (validate-root-library-stx! ctx root-stx)
    (let ((val (stx-e root-stx)))
      (unless (and (symbol? val)
                   (let ((s (symbol->string val)))
                     (and (> (string-length s) 1)
                          (char=? (string-ref s 0) #\:)
                          (valid-path-segments? (substring s 1 (string-length s))))))
        (raise-syntax-error
         #f
         "use-modules root must be a valid :package/root library symbol without '..' or trailing '/'"
         ctx root-stx))
      (symbol->string val)))

  (def (validate-module-path-stx! ctx mod-stx)
    (let ((val (stx-e mod-stx)))
      (unless (and (identifier? mod-stx)
                   (symbol? val)
                   (valid-path-segments? (symbol->string val)))
        (raise-syntax-error
         #f
         "use-modules module path must be a valid relative identifier without leading ':' or '..'"
         ctx mod-stx))
      (symbol->string val)))

  (def (validate-role-keyword-stx! ctx kw-stx)
    (let ((val (stx-e kw-stx)))
      (unless (and (keyword? val)
                   (valid-path-segments? (keyword->string val)))
        (raise-syntax-error
         #f
         "use-modules role selector must be a valid keyword (e.g. func:, types:, objects:)"
         ctx kw-stx))
      (keyword->string val)))

  (def (build-import-spec ctx lexical-stx root-str mod-str role-str item-stxs)
    (when (null? item-stxs)
      (raise-syntax-error
       #f
       "use-modules clause requires at least one imported identifier or '*'"
       ctx lexical-stx))
    (let* ((lib-sym (string->symbol (string-append root-str "/" mod-str "/" role-str)))
           (lib-stx (datum->syntax lexical-stx lib-sym)))
      (if (and (= (length item-stxs) 1)
               (identifier? (car item-stxs))
               (eq? (stx-e (car item-stxs)) '*))
        lib-stx
        (begin
          (for-each
           (lambda (item)
             (unless (and (identifier? item) (not (eq? (stx-e item) '*)))
               (raise-syntax-error
                #f
                "use-modules binding must be an identifier (use '*' alone for full role import)"
                ctx item)))
           item-stxs)
          (with-syntax ((lib lib-stx)
                        ((binding ...) item-stxs))
            #'(only-in lib binding ...))))))

  (def (proper-syntax-list stx)
    (and (stx-list? stx) (syntax->list stx)))

  (def (expand-use-clause ctx root-str clause-stx)
    (let ((parts (proper-syntax-list clause-stx)))
      (unless (and (list? parts) (>= (length parts) 2))
        (raise-syntax-error
         #f
         "use-modules clause must be (module sym ...), (module role: sym ...), or (module (role: sym ...) ...)"
         ctx clause-stx))
      (let* ((mod-stx (car parts))
             (mod-str (validate-module-path-stx! ctx mod-stx))
             (rest (cdr parts))
             (first-rest (car rest)))
        (cond
         ;; Grouped multi-role clauses: (mod (role1: sym ...) (role2: *))
         ((stx-pair? first-rest)
          (map (lambda (group-stx)
                 (let ((gparts (proper-syntax-list group-stx)))
                   (unless (and (list? gparts) (>= (length gparts) 2)
                                (keyword? (stx-e (car gparts))))
                     (raise-syntax-error
                      #f
                      "use-modules grouped entry must be (role: sym ...) or (role: *)"
                      ctx group-stx))
                   (let ((role-str (validate-role-keyword-stx! ctx (car gparts))))
                     (build-import-spec ctx mod-stx root-str mod-str role-str (cdr gparts)))))
               rest))
         ;; Single explicit role clause: (mod role: sym ...) or (mod role: *)
         ((keyword? (stx-e first-rest))
          (let ((role-str (validate-role-keyword-stx! ctx first-rest)))
            (list (build-import-spec ctx mod-stx root-str mod-str role-str (cdr rest)))))
         ;; Default public interface clause: (mod sym ...) or (mod *)
         (else
          (list (build-import-spec ctx mod-stx root-str mod-str "interface" rest))))))))

(defsyntax (use-modules stx)
  (let ((forms (proper-syntax-list stx)))
    (unless (and (list? forms) (>= (length forms) 3))
      (raise-syntax-error
       #f
       "use-modules requires a :package/root library symbol and at least one module clause"
       stx))
    (let* ((root-str (validate-root-library-stx! stx (cadr forms)))
           (clauses (cddr forms))
           (specs (apply append (map (lambda (c) (expand-use-clause stx root-str c)) clauses))))
      (with-syntax (((spec ...) specs))
        #'(import spec ...)))))

(defsyntax (define-module-importer stx)
  (syntax-case stx ()
    ((_ name root)
     (begin
       (unless (identifier? #'name)
         (raise-syntax-error
          #f
          "define-module-importer name must be an identifier"
          stx #'name))
       (validate-root-library-stx! stx #'root)
       #'(defsyntax (name call-stx)
           (syntax-case call-stx ()
             ((_ . clauses)
              #'(use-modules root . clauses))))))))
