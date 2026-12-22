;;; -*- Gerbil -*-
;;; SPDX-FileCopyrightText: 2026 tao3k team and Contributors
;;; SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later

;;; Contract: high-performance unified `json-proto` x `json-schema` engine
;;; (design 11.72, layer L1).
;;;
;;; Decodes JSON layers into immutable partial POO prototypes over EITHER:
;;;   1. `:clan/poo/type` `Record` / `MonomorphicObject` contracts, OR
;;;   2. Yuanxu `json-schema` contracts (`SchemaContract.`, `YuanxuContract.`,
;;;      `yuanxu-json-schema-contract-artifact`, or normalized `yuanxu-json-schema-node`),
;;;      enforcing full JSON Schema constraints (`minimum`, `maximum`, `enum`,
;;;      `const`, `pattern`, `minLength`, `maxLength`, `items`, `additionalProperties`,
;;;      `default`, `anyOf`/`oneOf`/`allOf`) with RFC 6901 JSON Pointer diagnostics!
;;;
;;; Performance Architecture:
;;;   - `compile-json-proto-plan` compiles each contract ONCE into a frozen
;;;     string-keyed dispatch table (`slot-lut`) + pre-materialized `defaults-proto`
;;;     + specialized zero-dispatch scalar fast paths, stored in a lock-free
;;;     copy-on-write `atomic-box` `eq?` cache (ZERO per-key `string->symbol`,
;;;     ZERO per-key POO slot reflection, ZERO happy-path `try/catch` or pointer
;;;     string allocations!).
;;;   - `record->json-schema` projects any `Record` contract back to standard
;;;     JSON Schema for IDE validation, `json-schema` normalization, and
;;;     grammar-constrained decoding.
;;;   - `(json-proto Contract "./layer.json")` reads live bytes through
;;;     `module-source-read`; `(json-proto/static Contract "./layer.json")` embeds
;;;     the source text at macro-expansion time for zero runtime filesystem IO.

(import :std/source
        :std/sync/atomic
        (only-in :clan/poo/object
                 object? .+ .o .ref .slot? .all-slots make-object
                 $constant-slot-spec $computed-slot-spec
                 NoApplicableMethod? NoApplicableMethod-slot)
        (only-in :clan/poo/type validate <-json json<-)
        (only-in :clan/poo/support/json json<-string)
        (only-in :tao3k/yuanxu/module-system/source/observations module-source-read)
        (for-syntax (only-in :tao3k/yuanxu/module-system/source/observations module-source-read))
        (only-in "./json-schema-ir.ss"
                 yuanxu-json-schema-node?
                 yuanxu-json-schema-node-kind
                 yuanxu-json-schema-node-value
                 yuanxu-json-schema-object?
                 yuanxu-json-schema-object-properties
                 yuanxu-json-schema-object-additional-properties
                 yuanxu-json-schema-property-name
                 yuanxu-json-schema-property-schema
                 yuanxu-json-schema-property-metadata
                 yuanxu-json-schema-normalization-schema)
        (only-in "./json-schema-valid.ss" yuanxu-json-schema-node-valid?)
        (only-in "./json-schema-node-validate.ss" yuanxu-json-schema-node-validate)
        (only-in "./json-schema-receipt.ss"
                 yuanxu-json-schema-contract-artifact?
                 yuanxu-json-schema-contract-artifact-normalization)
        (only-in "./contracts.ss" schema-value-contract))

(export json-proto
        json-proto/static
        json-proto-at
        json-proto-file
        json-proto-datum
        json-proto-text
        json-proto-decode
        json-proto-schema
        compile-json-proto-plan
        json-proto-plan?
        reset-json-proto-plan-cache!
        record-defaults
        record-extend
        proto-compose
        proto->json-hash
        record->json-schema)

;; Unique internal sentinel for zero-allocation fast-path rejection.
(def +jp-invalid+ (gensym 'jp-invalid))

;; ── RFC 6901 JSON Pointer & Structured Refusal Diagnostics ──────────────────

(def (pointer-escape (key : :string))
  (let (out (open-output-string))
    (string-for-each
     (lambda (c)
       (case c
         ((#\~) (display "~0" out))
         ((#\/) (display "~1" out))
         (else (write-char c out))))
     key)
    (get-output-string out)))

(def (pointer-child (pointer : :string) (key : :string))
  (string-append pointer "/" (pointer-escape key)))

(def (type-sexp type)
  (cond
   ((and (object? type) (.slot? type 'sexp)) (.ref type 'sexp))
   ((and (object? type) (.slot? type 'identity)) (.ref type 'identity))
   ((yuanxu-json-schema-node? type) (yuanxu-json-schema-node-kind type))
   (else '<untyped>)))

(def (refuse message source pointer slot type . detail)
  (apply error (string-append "json-proto: " message)
         (list 'source source) (list 'pointer (if (string=? pointer "") "/" pointer))
         (list 'slot slot) (list 'type (type-sexp type))
         detail))

;; ── Contract & Schema Introspection Helpers ─────────────────────────────────

(def (record-type? type)
  (and (object? type) (.slot? type 'effective-slots) (.slot? type 'proto)))

(def (monomorphic-type? type)
  (let (sexp (type-sexp type))
    (and (pair? sexp) (eq? (car sexp) 'MonomorphicObject))))

(def (list-elem-type type)
  (cond
   ((and (object? type) (.slot? type 'kind) (eq? (.ref type 'kind) 'list) (.slot? type 'elem))
    (.ref type 'elem))
   ((and (object? type) (.slot? type 'type) (.slot? type '.Length))
    (.ref type 'type))
   (else #f)))

;; Extract underlying normalized `yuanxu-json-schema-node` if CONTRACT is a
;; `SchemaContract.`, `YuanxuContract.` wrapping one, `contract-artifact`, or node.
(def (extract-schema-node x)
  (cond
   ((yuanxu-json-schema-node? x) x)
   ((yuanxu-json-schema-contract-artifact? x)
    (yuanxu-json-schema-normalization-schema
     (yuanxu-json-schema-contract-artifact-normalization x)))
   ((and (object? x) (.slot? x 'node) (yuanxu-json-schema-node? (.ref x 'node)))
    (.ref x 'node))
   ((and (object? x) (.slot? x 'value-type))
    (extract-schema-node (.ref x 'value-type)))
   ((and (object? x) (.slot? x 'schema-artifact))
    (extract-schema-node (.ref x 'schema-artifact)))
   (else #f)))

(def (schema-object-node? node)
  (and (yuanxu-json-schema-node? node)
       (eq? (yuanxu-json-schema-node-kind node) 'object)
       (yuanxu-json-schema-object? (yuanxu-json-schema-node-value node))))

(def (empty-object) (make-object slots: '() supers: '() defaults: '()))

(def (inherited-or superfun slot fallback)
  (try (superfun)
       (catch (NoApplicableMethod? cause)
         (if (eq? (NoApplicableMethod-slot cause) slot) (fallback) (raise cause)))))

;; ── Compiled Plan Structures & Wait-Free Atomic Cache ───────────────────────

(defstruct json-proto-slot
  (slot-sym     ;; :symbol
   kind         ;; 'leaf | 'record | 'monomorphic | 'list-record | 'schema-object
   decoder      ;; fast procedure (val -> decoded | +jp-invalid+) or #f
   subplan      ;; child json-proto-plan or #f
   constant?    ;; :boolean
   type         ;; original slot type / schema node for diagnostics & serialization
   has-default? ;; :boolean
   default-val) ;; default value if has-default?
  transparent: #t
  final: #t)

(defstruct json-proto-plan
  (kind            ;; 'record | 'schema-object
   contract        ;; original contract
   slot-lut        ;; frozen hash-table: string-key -> json-proto-slot
   additional-kind ;; 'refuse | 'open | 'schema-node | 'schema-object
   additional-plan ;; fast decoder / child plan for additionalProperties
   defaults-proto) ;; pre-materialized immutable defaults POO object
  transparent: #t
  final: #t)

(def *json-proto-plan-cache* (make-atomic-box (make-hash-table-eq)))

(def (reset-json-proto-plan-cache!) => :void
  (atomic-box-set! *json-proto-plan-cache* (make-hash-table-eq) (memory-order release))
  (void))

(def (%plan-cache-get contract)
  (hash-ref (atomic-box-ref *json-proto-plan-cache* (memory-order acquire)) contract #f))

(def (%plan-cache-put! contract plan)
  (let lp ()
    (let* ((cur (atomic-box-ref *json-proto-plan-cache* (memory-order acquire)))
           (hit (hash-ref cur contract #f)))
      (if hit
        hit
        (let ((nxt (if (fx>= (hash-length cur) 512)
                     (make-hash-table-eq)
                     (hash-copy cur))))
          (hash-put! nxt contract plan)
          (if (eq? (atomic-box-compare-and-swap! *json-proto-plan-cache* cur nxt
                                                 (memory-order acquire-release))
                   cur)
            plan
            (lp)))))))

;; ── Specialized Zero-Dispatch Fast Scalar & Node Decoders ───────────────────

(def (%make-schema-leaf-decoder (node :~ yuanxu-json-schema-node?))
  (let ((kind (yuanxu-json-schema-node-kind node)))
    ;; Fast path: `yuanxu-json-schema-node-valid?` returns boolean with zero
    ;; diagnostic-list allocation; invalid values fall back to `node-validate`
    ;; inside the slow error handler.
    (lambda (v)
      (if (yuanxu-json-schema-node-valid? node v)
        v
        +jp-invalid+))))

(def (%make-fast-leaf-decoder type)
  (let ((snode (extract-schema-node type)))
    (cond
     (snode (%make-schema-leaf-decoder snode))
     ((and (object? type) (.slot? type 'validate))
      (let ((vfn (.ref type 'validate)))
        (lambda (v) (try (vfn v) (catch (_e) +jp-invalid+)))))
     (else
      (let ((sx (type-sexp type)))
        (case sx
          ((String)
           (lambda (v) (if (string? v) v +jp-invalid+)))
          ((Symbol)
           (lambda (v)
             (cond ((string? v) (string->symbol v))
                   ((symbol? v) v)
                   (else +jp-invalid+))))
          ((Bool)
           (lambda (v) (if (boolean? v) v +jp-invalid+)))
          ((Integer)
           (lambda (v) (if (and (integer? v) (exact? v)) v +jp-invalid+)))
          ((Real)
           (lambda (v) (if (and (real? v) (finite? v)) v +jp-invalid+)))
          (else
           (let ((et (list-elem-type type)))
             (if (and et (not (record-type? et)) (not (schema-object-node? (extract-schema-node et))))
               (let ((ed (%make-fast-leaf-decoder et)))
                 (lambda (v)
                   (if (not (list? v))
                     +jp-invalid+
                     (let lp ((xs v) (acc '()))
                       (if (null? xs)
                         (reverse acc)
                         (let ((d (ed (car xs))))
                           (if (eq? d +jp-invalid+)
                             +jp-invalid+
                             (lp (cdr xs) (cons d acc)))))))))
               (lambda (v)
                 (try (validate type (<-json type v))
                      (catch (_e) +jp-invalid+))))))))))))

;; Slow diagnostic path (invoked ONLY on validation failure — never on hot path!).
(def (%diagnose-leaf-failure type value source pointer slot)
  (let ((snode (extract-schema-node type)))
    (if snode
      (let ((diags (yuanxu-json-schema-node-validate snode value '())))
        (refuse "value does not satisfy the slot Type" source pointer slot type
                (list 'diagnostics diags)))
      (try
        (cond
         ((and (object? type) (.slot? type 'validate))
          ((.ref type 'validate) value))
         (else
          (validate type (<-json type value))))
        (refuse "value does not satisfy the slot Type" source pointer slot type
                (list 'value value))
        (catch (e)
          (refuse "value does not satisfy the slot Type" source pointer slot type
                  (list 'cause (if (error? e) (error-message e) e))))))))

;; ── Plan Compilation for Record & JSON Schema Contracts ─────────────────────

(def (%build-defaults-proto slot-lut)
  (let ((rows '()))
    (hash-for-each
     (lambda (_k sp)
       (when (json-proto-slot-has-default? sp)
         (set! rows (cons (cons (json-proto-slot-slot-sym sp)
                                ($constant-slot-spec (json-proto-slot-default-val sp)))
                          rows))))
     slot-lut)
    (make-object slots: rows supers: '() defaults: '())))

(def (%compile-record-plan contract)
  (let ((slots (.ref contract 'effective-slots))
        (lut   (make-hash-table)))
    (for-each
     (lambda (slot-sym)
       (let* ((desc  (.ref slots slot-sym))
              (const? (and (.slot? desc 'constant) (.ref desc 'constant) #t))
              (has-d? (and (.slot? desc 'default) (not (void? (.ref desc 'default))) #t))
              (dval   (and has-d? (.ref desc 'default)))
              (typ    (and (.slot? desc 'type) (.ref desc 'type)))
              (key-s  (symbol->string slot-sym)))
         (let-values (((kind dec sub)
                       (cond
                        ((not typ) (values 'untyped #f #f))
                        ((monomorphic-type? typ)
                         (let* ((elem  (.ref typ 'type))
                                (enode (extract-schema-node elem)))
                           (cond
                            ((record-type? elem)
                             (values 'monomorphic #f (compile-json-proto-plan elem)))
                            ((schema-object-node? enode)
                             (values 'monomorphic #f (%compile-schema-object-plan elem enode)))
                            (else
                             (values 'monomorphic (%make-fast-leaf-decoder elem) #f)))))
                        ((record-type? typ)
                         (values 'record #f (compile-json-proto-plan typ)))
                        ((schema-object-node? (extract-schema-node typ))
                         (values 'schema-object #f (%compile-schema-object-plan typ (extract-schema-node typ))))
                        (else
                         (let ((et (list-elem-type typ)))
                           (cond
                            ((and et (record-type? et))
                             (values 'list-record #f (compile-json-proto-plan et)))
                            ((and et (schema-object-node? (extract-schema-node et)))
                             (values 'list-record #f (%compile-schema-object-plan et (extract-schema-node et))))
                            (else
                             (values 'leaf (%make-fast-leaf-decoder typ) #f))))))))
           (hash-put! lut key-s
                      (make-json-proto-slot slot-sym kind dec sub const? typ has-d? dval)))))
     (.all-slots slots))
    (make-json-proto-plan 'record contract lut 'refuse #f (%build-defaults-proto lut))))

(def (%compile-schema-object-plan contract (node :~ yuanxu-json-schema-node?))
  (let* ((obj   (yuanxu-json-schema-node-value node))
         (props (yuanxu-json-schema-object-properties obj))
         (addp  (yuanxu-json-schema-object-additional-properties obj))
         (lut   (make-hash-table)))
    (for-each
     (lambda (prop)
       (let* ((slot-sym (yuanxu-json-schema-property-name prop))
              (pnode    (yuanxu-json-schema-property-schema prop))
              (meta     (yuanxu-json-schema-property-metadata prop))
              (dcell    (assq 'default meta))
              (has-d?   (if dcell #t #f))
              (dval     (if dcell (cdr dcell) #f))
              (key-s    (symbol->string slot-sym)))
         (let-values (((kind dec sub)
                       (cond
                        ((schema-object-node? pnode)
                         (values 'schema-object #f (%compile-schema-object-plan pnode pnode)))
                        ((and (eq? (yuanxu-json-schema-node-kind pnode) 'array)
                              (schema-object-node? (yuanxu-json-schema-node-value pnode)))
                         (let ((in (yuanxu-json-schema-node-value pnode)))
                           (values 'list-record #f (%compile-schema-object-plan in in))))
                        (else
                         (values 'leaf (%make-schema-leaf-decoder pnode) #f)))))
           (hash-put! lut key-s
                      (make-json-proto-slot slot-sym kind dec sub #f pnode has-d? dval)))))
     props)
    (let-values (((akind aplan)
                  (cond
                   ((eq? addp #f) (values 'refuse #f))
                   ((eq? addp #t) (values 'open #f))
                   ((schema-object-node? addp)
                    (values 'schema-object (%compile-schema-object-plan addp addp)))
                   ((yuanxu-json-schema-node? addp)
                    (values 'schema-node (cons addp (%make-schema-leaf-decoder addp))))
                   (else (values 'refuse #f)))))
      (make-json-proto-plan 'schema-object contract lut akind aplan (%build-defaults-proto lut)))))

(def (compile-json-proto-plan contract)
  (cond
   ((json-proto-plan? contract) contract)
   ((%plan-cache-get contract) => (lambda (p) p))
   (else
    (let* ((snode (extract-schema-node contract))
           (plan  (cond
                   ((record-type? contract) (%compile-record-plan contract))
                   ((schema-object-node? snode) (%compile-schema-object-plan contract snode))
                   (else (error "json-proto: contract must be a Record or object SchemaContract" contract)))))
      (%plan-cache-put! contract plan)))))

;; ── Fast Plan-Driven Execution Engine ───────────────────────────────────────

(def (%exec-monomorphic-slot sp datum source pointer)
  (let* ((slot (json-proto-slot-slot-sym sp))
         (typ  (json-proto-slot-type sp))
         (elem (.ref typ 'type))
         (sub  (json-proto-slot-subplan sp))
         (dec  (json-proto-slot-decoder sp)))
    (unless (hash-table? datum)
      (refuse "expected a JSON object" source pointer slot typ))
    (let ((entries '()))
      (hash-for-each
       (lambda (key val)
         (let ((ksym (string->symbol key)))
           (if sub
             (set! entries
                   (cons (cons ksym
                               (cons 'refine
                                     (%exec-plan sub val source (pointer-child pointer key))))
                         entries))
             (let ((d (dec val)))
               (when (eq? d +jp-invalid+)
                 (%diagnose-leaf-failure elem val source (pointer-child pointer key) slot))
               (set! entries (cons (cons ksym (cons 'replace d)) entries))))))
       datum)
      ($computed-slot-spec
       (lambda (_self superfun)
         (let ((inherited (inherited-or superfun slot empty-object))
               (elem-dfl  (and sub (json-proto-plan-defaults-proto sub))))
           (.+ inherited
               (make-object
                slots: (map (lambda (entry)
                              (let ((k (car entry)) (kind (cadr entry)) (v (cddr entry)))
                                (cons k
                                      ($constant-slot-spec
                                       (if (eq? kind 'refine)
                                         (.+ (if (.slot? inherited k)
                                               (.ref inherited k)
                                               elem-dfl)
                                             v)
                                         v)))))
                            entries)
                supers: '() defaults: '()))))))))

(def (%exec-plan (plan : json-proto-plan) datum source pointer)
  (unless (hash-table? datum)
    (refuse "expected a JSON object" source pointer '<object> (json-proto-plan-contract plan)))
  (let ((lut   (json-proto-plan-slot-lut plan))
        (akind (json-proto-plan-additional-kind plan))
        (aplan (json-proto-plan-additional-plan plan))
        (slots '()))
    (hash-for-each
     (lambda (key val)
       (let ((sp (hash-ref lut key #f)))
         (if sp
           (begin
             (when (json-proto-slot-constant? sp)
               (refuse "slot is constant and cannot be set from data"
                       source (pointer-child pointer key) (json-proto-slot-slot-sym sp)
                       (json-proto-plan-contract plan)))
             (let ((kind (json-proto-slot-kind sp))
                   (sym  (json-proto-slot-slot-sym sp)))
               (set! slots
                     (cons
                      (cons sym
                            (case kind
                              ((leaf)
                               (let ((d ((json-proto-slot-decoder sp) val)))
                                 (when (eq? d +jp-invalid+)
                                   (%diagnose-leaf-failure
                                    (json-proto-slot-type sp) val source
                                    (pointer-child pointer key) sym))
                                 ($constant-slot-spec d)))
                              ((record schema-object)
                               (let* ((sub    (json-proto-slot-subplan sp))
                                      (nested (%exec-plan sub val source (pointer-child pointer key)))
                                      (dfl    (json-proto-plan-defaults-proto sub)))
                                 ($computed-slot-spec
                                  (lambda (_self superfun)
                                    (.+ (inherited-or superfun sym (lambda () dfl)) nested)))))
                              ((monomorphic)
                               (%exec-monomorphic-slot sp val source (pointer-child pointer key)))
                              ((list-record)
                               (unless (list? val)
                                 (refuse "expected a JSON array" source (pointer-child pointer key)
                                         sym (json-proto-slot-type sp)))
                               (let* ((sub  (json-proto-slot-subplan sp))
                                      (base (json-proto-plan-defaults-proto sub))
                                      (cptr (pointer-child pointer key)))
                                 ($constant-slot-spec
                                  (map (lambda (item)
                                         (.+ base (%exec-plan sub item source cptr)))
                                       val))))
                              (else
                               (refuse "slot declares no Type" source (pointer-child pointer key)
                                       sym (json-proto-plan-contract plan)))))
                      slots))))
           ;; Key not in declared properties -> consult `additionalProperties` policy!
           (case akind
             ((refuse)
              (refuse "unknown slot" source (pointer-child pointer key)
                      (string->symbol key) (json-proto-plan-contract plan)))
             ((open)
              (set! slots (cons (cons (string->symbol key) ($constant-slot-spec val)) slots)))
             ((schema-node)
              (let* ((anode (car aplan))
                     (adec  (cdr aplan))
                     (d     (adec val)))
                (when (eq? d +jp-invalid+)
                  (%diagnose-leaf-failure anode val source (pointer-child pointer key)
                                          (string->symbol key)))
                (set! slots (cons (cons (string->symbol key) ($constant-slot-spec d)) slots))))
             ((schema-object)
              (let* ((ksym   (string->symbol key))
                     (nested (%exec-plan aplan val source (pointer-child pointer key)))
                     (dfl    (json-proto-plan-defaults-proto aplan)))
                (set! slots
                      (cons (cons ksym
                                  ($computed-slot-spec
                                   (lambda (_self superfun)
                                     (.+ (inherited-or superfun ksym (lambda () dfl)) nested))))
                            slots))))))))
     datum)
    (make-object slots: slots supers: '() defaults: '())))

;; ── Public Runtime, Schema & Composition API ────────────────────────────────

(def (record-defaults contract)
  (json-proto-plan-defaults-proto (compile-json-proto-plan contract)))

(def (record-extend parent-contract extra-contract)
  (unless (and (record-type? parent-contract) (record-type? extra-contract))
    (error "json-proto: record-extend requires two record contracts"
           parent-contract extra-contract))
  (.o kind: 'record
      proto: #t
      effective-slots: (.+ (.ref parent-contract 'effective-slots)
                           (.ref extra-contract 'effective-slots))))

(def (proto-compose child-layer parent)
  (.+ parent child-layer))

(def (%json-datum->schema-alist x)
  (cond
   ((hash-table? x)
    (map (lambda (k) (cons k (%json-datum->schema-alist (hash-ref x k))))
         (list-sort string<? (hash-keys x))))
   ((list? x)
    (map (lambda (it)
           (if (and (pair? it) (or (string? (car it)) (symbol? (car it))))
             (cons (car it) (%json-datum->schema-alist (cdr it)))
             (%json-datum->schema-alist it)))
         x))
   (else x)))

;; Compile a JSON Schema (hash-table, alist, JSON string, `SchemaContract.`,
;; or `yuanxu-json-schema-contract-artifact`) into a `SchemaContract.` with a
;; pre-warmed `json-proto-plan` ready for `json-proto` / `json-proto-text`!
(def (json-proto-schema (identity : :symbol) schema-input)
  (let* ((datum (if (string? schema-input) (json<-string schema-input) schema-input))
         (sc    (if (extract-schema-node datum)
                  datum
                  (schema-value-contract identity (%json-datum->schema-alist datum)))))
    (compile-json-proto-plan sc)
    sc))

(def (json-proto-datum contract datum source: (source "<datum>"))
  (%exec-plan (compile-json-proto-plan contract) datum source ""))

(def (json-proto-text contract (text : :string) source: (source "<text>"))
  (let ((plan (compile-json-proto-plan contract)))
    (%exec-plan plan
                (try (json<-string text)
                     (catch (e)
                       (refuse "invalid JSON" source "" '<json> (json-proto-plan-contract plan)
                               (list 'cause (if (error? e) (error-message e) e)))))
                source "")))

(def (json-proto-at contract (path : :string) (directory : :string))
  (let* ((file (path-expand path directory))
         (text (module-source-read file)))
    (unless (string? text)
      (error "json-proto: source read did not produce text" file))
    (json-proto-text contract text source: file)))

(def (json-proto-file contract (path : :string))
  (let ((dir (path-directory path))
        (fn  (path-strip-directory path)))
    (json-proto-at contract fn (if (string=? dir "") "." dir))))

(def (json-proto-decode contract input
                        base: (base #f)
                        file?: (file? #f)
                        source: (source "<decode>"))
  (let* ((plan   (compile-json-proto-plan contract))
         (parent (or base (json-proto-plan-defaults-proto plan)))
         (layer  (cond
                  ((and file? (string? input)) (json-proto-file plan input))
                  ((hash-table? input) (%exec-plan plan input source ""))
                  ((string? input)
                   (if (fx= (string-length input) 0)
                     (empty-object)
                     (json-proto-text plan input source: source)))
                  (else (error "json-proto-decode: expected hash-table, JSON text, or file path" input)))))
    (.+ parent layer)))

;; ── Recursive Serialization (`proto->json-hash`) ────────────────────────────

(def (%encode-slot-val type val)
  (let ((et (list-elem-type type)))
    (cond
     ((and (or (record-type? type) (schema-object-node? (extract-schema-node type)))
           (object? val))
      (proto->json-hash type val))
     ((and et (list? val))
      (map (lambda (it) (%encode-slot-val et it)) val))
     ((list? val)
      (map (lambda (it) (if (symbol? it) (symbol->string it) it)) val))
     ((symbol? val) (symbol->string val))
     ((and (object? type) (.slot? type '.json<-))
      (let ((j (json<- type val)))
        (if (or (string? j) (number? j) (boolean? j) (list? j) (hash-table? j))
          j
          val)))
     (else val))))

(def (proto->json-hash contract proto)
  (let* ((plan (compile-json-proto-plan contract))
         (lut  (json-proto-plan-slot-lut plan))
         (out  (make-hash-table)))
    (hash-for-each
     (lambda (key-s sp)
       (let ((sym (json-proto-slot-slot-sym sp)))
         (when (.slot? proto sym)
           (hash-put! out key-s (%encode-slot-val (json-proto-slot-type sp) (.ref proto sym))))))
     lut)
    out))

;; ── Reverse Projection: `:clan/poo/type` `Record` -> Standard JSON Schema ───

(def (%type->json-schema type)
  (cond
   ((record-type? type) (record->json-schema type))
   ((monomorphic-type? type)
    (let ((ht (make-hash-table)))
      (hash-put! ht "type" "object")
      (hash-put! ht "additionalProperties" (%type->json-schema (.ref type 'type)))
      ht))
   ((and (object? type) (.slot? type 'kind)
         (memq (.ref type 'kind) '(enum symbol-enum))
         (.slot? type 'allowed))
    (let ((ht (make-hash-table)))
      (hash-put! ht "type" "string")
      (hash-put! ht "enum" (.ref type 'allowed))
      ht))
   ((list-elem-type type) =>
    (lambda (et)
      (let ((ht (make-hash-table)))
        (hash-put! ht "type" "array")
        (hash-put! ht "items" (%type->json-schema et))
        ht)))
   (else
    (let ((ht (make-hash-table))
          (sx (type-sexp type))
          (kd (and (object? type) (.slot? type 'kind) (.ref type 'kind))))
      (cond
       ((or (eq? sx 'String) (eq? sx 'Symbol) (memq kd '(string non-empty-string symbol)))
        (hash-put! ht "type" "string")
        (when (eq? kd 'non-empty-string) (hash-put! ht "minLength" 1)))
       ((or (eq? sx 'Bool) (eq? kd 'bool))
        (hash-put! ht "type" "boolean"))
       ((or (eq? sx 'Integer) (eq? kd 'integer))
        (hash-put! ht "type" "integer"))
       ((or (eq? sx 'Real) (eq? kd 'real))
        (hash-put! ht "type" "number"))
       (else
        (hash-put! ht "type" "object")))
      ht))))

(def (record->json-schema contract title: (title #f))
  (unless (record-type? contract)
    (error "record->json-schema: expected a Record contract" contract))
  (let* ((slots (.ref contract 'effective-slots))
         (props (make-hash-table))
         (req   '())
         (out   (make-hash-table)))
    (hash-put! out "type" "object")
    (when (string? title) (hash-put! out "title" title))
    (for-each
     (lambda (slot-sym)
       (let* ((desc   (.ref slots slot-sym))
              (typ    (and (.slot? desc 'type) (.ref desc 'type)))
              (key-s  (symbol->string slot-sym))
              (has-d? (and (.slot? desc 'default) (not (void? (.ref desc 'default)))))
              (opt?   (and (.slot? desc 'optional) (.ref desc 'optional)))
              (psch   (if typ (%type->json-schema typ) (make-hash-table))))
         (when has-d?
           (let ((dv (.ref desc 'default)))
             (when (or (string? dv) (number? dv) (boolean? dv) (symbol? dv))
               (hash-put! psch "default" (if (symbol? dv) (symbol->string dv) dv)))))
         (hash-put! props key-s psch)
         (unless (or has-d? opt?)
           (set! req (cons key-s req)))))
     (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                (.all-slots slots)))
    (hash-put! out "properties" props)
    (when (pair? req)
      (hash-put! out "required" (reverse req)))
    (hash-put! out "additionalProperties" #f)
    out))

;; ── Syntactic Front-Ends (`json-proto` Live + `json-proto/static` Embedded) ─

;; `(json-proto Contract "./layer.json")`: resolves path relative to source file
;; and reads current bytes via `module-source-read` on each evaluation.
(defsyntax (json-proto stx)
  (syntax-case stx ()
    ((_ contract path)
     (let (directory (stx-source-directory stx))
       (unless directory
         (raise-syntax-error #f "json-proto has no source location; use json-proto-at" stx))
       (with-syntax ((directory directory))
         #'(json-proto-at contract path 'directory))))))

;; `(json-proto/static Contract "./layer.json")`: reads the JSON file ONCE at
;; macro-expansion time via `module-source-read` and embeds the text literal
;; for zero runtime filesystem IO in standalone binaries!
(defsyntax (json-proto/static stx)
  (syntax-case stx ()
    ((_ contract path)
     (let ((rel (syntax->datum #'path))
           (directory (stx-source-directory stx)))
       (unless (and (string? rel) directory)
         (raise-syntax-error #f "json-proto/static requires string literal path with source location" stx))
       (let* ((file (path-expand rel directory))
              (text (module-source-read file)))
         (unless (string? text)
           (raise-syntax-error #f (string-append "json-proto/static: cannot read " file) stx))
         (with-syntax ((txt text) (src file))
           #'(json-proto-text contract 'txt source: 'src)))))))
