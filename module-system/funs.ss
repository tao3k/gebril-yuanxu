;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;;
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Pure Module System queries over runtime slots. No source file is loaded and no
;;; product-specific descriptor is admitted here.

(import (runtime: :clan/poo/object))

(export yuanxu-module-phase-file
        yuanxu-module-hook-values
        yuanxu-module-flag-enabled?
        yuanxu-module-flags-enabled?
        yuanxu-module-depth-value
        yuanxu-module-depth-before?
        yuanxu-module-phase-order)

(def (module-context-alist-ref/default entries key default-value)
  (using (entries : :list)
    (let (entry (assoc key entries))
    (if entry (cdr entry) default-value))))

(def (yuanxu-module-phase-file (module :~ object?) phase . maybe-default)
  (module-context-alist-ref/default
   (.ref module 'phase-files)
   phase
   (if (null? maybe-default) #f (car maybe-default))))

(def (yuanxu-module-hook-values (module :~ object?) hook-id)
  (let (value
        (module-context-alist-ref/default
         (.ref module 'hooks)
         hook-id
         '()))
    (if (list? value) value (list value))))

(def (module-context-flag-key flag)
  (if (symbol? flag) (symbol->string flag) flag))

(def (module-context-negative-flag? flag) => :boolean
  (let (key (module-context-flag-key flag))
    (if (and (string? key)
             (> (string-length key) 0)
             (char=? (string-ref key 0) #\-))
      #t #f)))

(def (module-context-positive-flag flag)
  (let (key (module-context-flag-key flag))
    (if (module-context-negative-flag? flag)
      (string->symbol
       (string-append "+" (substring key 1 (string-length key))))
      flag)))

(def (module-context-flag-equal? left right) => :boolean
  (if (equal? (module-context-flag-key left)
              (module-context-flag-key right))
    #t #f))

(def (module-context-flag-present? flags flag)
  (using (flags :- :list)
    (cond
   ((null? flags) #f)
   ((module-context-flag-equal? (car flags) flag) #t)
   (else
    (module-context-flag-present? (cdr flags) flag)))))

(def (yuanxu-module-flag-enabled? (module :~ object?) flag) => :boolean
  (if (module-context-negative-flag? flag)
    (if (module-context-flag-present?
         (.ref module 'flags)
         (module-context-positive-flag flag))
      #f #t)
    (module-context-flag-present? (.ref module 'flags) flag)))

(def (yuanxu-module-flags-enabled? (module :~ object?) (flags : :list)) => :boolean
  (cond
   ((null? flags) #t)
   ((yuanxu-module-flag-enabled? module (car flags))
    (yuanxu-module-flags-enabled? module (cdr flags)))
   (else #f)))

(def (module-context-depth-part depth phase)
  (let (value
        (cond
         ((pair? depth)
          (if (eq? phase 'init) (car depth) (cdr depth)))
         ((number? depth) depth)
         (else 0)))
    (if (number? value) value 0)))

(def (yuanxu-module-depth-value (module :~ object?) phase)
  (module-context-depth-part (.ref module 'depth) phase))

(def (yuanxu-module-depth-before? (left :~ object?) (right :~ object?) phase) => :boolean
  (if (< (yuanxu-module-depth-value left phase)
         (yuanxu-module-depth-value right phase))
    #t #f))

(def (module-context-insert-by-depth module modules phase)
  (using ((module :~ object?) (modules :- :list))
    (cond
   ((null? modules) (list module))
   ((yuanxu-module-depth-before? module (car modules) phase)
    (cons module modules))
   (else
    (cons (car modules)
          (module-context-insert-by-depth module (cdr modules) phase))))))

;;; Equal-depth order is stable: a new item follows existing equal items.
(def (module-context-phase-order/add modules sorted phase)
  (using ((modules :- :list) (sorted :- :list))
    (if (null? modules)
    sorted
    (module-context-phase-order/add
     (cdr modules)
     (module-context-insert-by-depth (car modules) sorted phase)
     phase))))

(def (yuanxu-module-phase-order (modules : :list) . maybe-phase)
  (module-context-phase-order/add
   modules
   '()
   (if (null? maybe-phase) 'config (car maybe-phase))))
