#!r6rs
;;; (openapi-check): a JSON value checked against a schema of an OpenAPI
;;; 3.1 document, for tests/test-openapi.sps (slice 13). JSON is as
;;; (jsonparse easy) holds it: an object an alist with string keys, '()
;;; the empty one; an array a vector; #t, #f; the symbol null. Test-only:
;;; it lives in tests/. Pure.
;;;
;;; The keywords of JSON Schema 2020-12 the description uses, and no more:
;;;
;;;   checked    $ref (into the document: #/...), type (a name or an array
;;;              of names: string, number, integer, boolean, null, array,
;;;              object; 1.0 is an integer, 1.5 a number), properties,
;;;              required, additionalProperties (false or a schema),
;;;              propertyNames (each member's name, as a string, against
;;;              a schema), minProperties, items, enum, const, oneOf,
;;;              anyOf, allOf, minItems, maxItems, minLength and maxLength
;;;              (in code points), minimum, maximum, pattern (by
;;;              (openapi-pattern), which reads the forms it lists; a
;;;              pattern in another form is an error)
;;;              format: uuid (any version, either case) and uri (as
;;;              the server judges one: (uri easy)'s uri-string?); any
;;;              other format is an error
;;;   accepted   the notes description, title, examples, default,
;;;              deprecated
;;;
;;; Any other keyword is an error, from either procedure: a misspelt one
;;; must not pass as a note. A $ref's siblings apply beside it, as 3.1 has
;;; them. To check a new keyword, add it to `checked` and to `keyword`.
(library (openapi-check)
  (export schema-errors schema-keywords-unknown resolve-ref)
  (import (rnrs)
          (only (jsonparse easy) json->string)
          (only (openapi-pattern) pattern->sre pattern-matches?)
          (only (uri easy) uri-string?))

  (define checked
    '("$ref" "type" "properties" "required" "additionalProperties" "propertyNames" "minProperties" "items"
      "enum" "const" "oneOf" "anyOf" "allOf" "minItems" "maxItems" "minLength" "maxLength" "minimum" "maximum"
      "pattern" "format"))
  (define unchecked '("description" "title" "examples" "default" "deprecated"))
  (define type-names '("string" "number" "integer" "boolean" "null" "array" "object"))

  ;; How far schemas may nest in one check: past it, a $ref loops.
  (define max-depth 256)

  (define (s+ . xs) (apply string-append xs))

  (define uuid-pattern "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

  ;; formats : (Listof (Pair String (String -> Boolean)))     each format read, and its judge
  (define formats
    (list (cons "uuid" (lambda (s) (pattern-matches? uuid-pattern s)))
          (cons "uri" (lambda (s) (guard (e (#t #f)) (and (uri-string? s) #t))))))

  ;; pattern-fault : Any -> (U String #f)
  ;; Why X is no pattern (openapi-pattern) reads, as "the pattern X is not
  ;; understood: why"; #f when it reads it.
  (define (pattern-fault x)
    (if (string? x)
        (guard (e (#t (s+ "the pattern " x " is not understood"
                          (if (message-condition? e) (s+ ": " (condition-message e)) ""))))
          (pattern->sre x)
          #f)
        "a pattern that is no string"))

  ;; json-object? : Any -> Boolean     an alist with string keys
  (define (json-object? v)
    (and (list? v) (for-all (lambda (m) (and (pair? m) (string? (car m)))) v)))

  (define (member-value j name)
    (let ((m (and (json-object? j) (assoc name j)))) (and m (cdr m))))

  ;; show : Any -> String     V as JSON text, or as `write` writes it when it is not JSON
  (define (show v)
    (guard (e (#t (call-with-string-output-port (lambda (p) (write v p)))))
      (json->string v)))

  ;; json-equal? : Json Json -> Boolean     objects as unordered members, numbers by value
  (define (json-equal? a b)
    (cond ((and (json-object? a) (json-object? b))
           (and (= (length a) (length b))
                (for-all (lambda (m) (let ((n (assoc (car m) b))) (and n (json-equal? (cdr m) (cdr n))))) a)))
          ((and (vector? a) (vector? b))
           (and (= (vector-length a) (vector-length b))
                (for-all json-equal? (vector->list a) (vector->list b))))
          ((and (number? a) (number? b)) (= a b))
          (else (equal? a b))))

  ;; kind : Any -> String     V's JSON type's name
  (define (kind v)
    (cond ((string? v) "string")
          ((boolean? v) "boolean")
          ((eq? v 'null) "null")
          ((vector? v) "array")
          ((and (number? v) (real? v)) (if (integer? v) "integer" "number"))
          ((json-object? v) "object")
          (else "no JSON")))

  ;; has-type? : Json String -> Boolean
  (define (has-type? v t)
    (cond ((string=? t "string") (string? v))
          ((string=? t "number") (and (number? v) (real? v)))
          ((string=? t "integer") (and (number? v) (real? v) (integer? v)))
          ((string=? t "boolean") (boolean? v))
          ((string=? t "null") (eq? v 'null))
          ((string=? t "array") (vector? v))
          ((string=? t "object") (json-object? v))
          (else #f)))

  (define (split-on s c)
    (let loop ((i 0) (start 0) (acc '()))
      (cond ((= i (string-length s)) (reverse (cons (substring s start i) acc)))
            ((char=? (string-ref s i) c) (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
            (else (loop (+ i 1) start acc)))))

  ;; pointer-unescape : String -> String     ~1 as /, then ~0 as ~
  (define (pointer-unescape s)
    (let loop ((cs (string->list s)) (acc '()))
      (cond ((null? cs) (list->string (reverse acc)))
            ((and (char=? (car cs) #\~) (pair? (cdr cs)) (char=? (cadr cs) #\1)) (loop (cddr cs) (cons #\/ acc)))
            ((and (char=? (car cs) #\~) (pair? (cdr cs)) (char=? (cadr cs) #\0)) (loop (cddr cs) (cons #\~ acc)))
            (else (loop (cdr cs) (cons (car cs) acc))))))

  ;; pointer-escape : String -> String     ~ as ~0, / as ~1
  (define (pointer-escape s)
    (apply string-append
           (map (lambda (c) (cond ((char=? c #\~) "~0") ((char=? c #\/) "~1") (else (string c))))
                (string->list s))))

  ;; resolve-ref : Json String -> (U Json #f)
  ;; What REF, a reference into DOCUMENT ("#/a/b", JSON Pointer's ~0 and ~1
  ;; unescaped), names in it; #f when it names nothing, or is no reference
  ;; into the document.
  (define (resolve-ref doc ref)
    (and (string? ref)
         (>= (string-length ref) 2)
         (string=? (substring ref 0 2) "#/")
         (let loop ((v doc) (parts (split-on (substring ref 2 (string-length ref)) #\/)))
           (cond ((null? parts) v)
                 ((json-object? v)
                  (let ((m (assoc (pointer-unescape (car parts)) v)))
                    (and m (loop (cdr m) (cdr parts)))))
                 (else #f)))))

  ;; schema-errors : Json Json Json -> (Listof String)
  ;; Where VALUE does not fit SCHEMA, a schema of DOCUMENT, each as "PATH:
  ;; what", PATH into VALUE ($, $.member, $[index]); empty when it fits. An
  ;; unknown keyword, a type that names no type and a $ref that names
  ;; nothing are errors too.
  (define (schema-errors doc schema value)
    (errors doc schema value "$" 0))

  (define (errors doc schema v path depth)
    (cond ((> depth max-depth) (list (s+ path ": schemas nest past " (number->string max-depth) ": a $ref loop")))
          ((eq? schema #t) '())
          ((eq? schema #f) (list (s+ path ": no value fits the schema false")))
          ((not (json-object? schema)) (list (s+ path ": a schema that is no object: " (show schema))))
          (else (apply append (map (lambda (m) (keyword doc schema (car m) (cdr m) v path depth)) schema)))))

  (define (member-path path name) (s+ path "." name))

  (define (type-words ts)
    (let loop ((ts ts) (out ""))
      (cond ((null? ts) out)
            ((string=? out "") (loop (cdr ts) (car ts)))
            (else (loop (cdr ts) (s+ out " or " (car ts)))))))

  ;; branches : String Natural (Listof (Listof String)) -> (Listof String)
  ;; Each branch's errors, each under its name: "oneOf[0] $: ...".
  (define (branches name results)
    (let loop ((rs results) (k 0) (acc '()))
      (if (null? rs)
          acc
          (loop (cdr rs) (+ k 1)
                (append acc (map (lambda (e) (s+ name "[" (number->string k) "] " e)) (car rs)))))))

  ;; keyword : Json Json String Json Json String Natural -> (Listof String)
  ;; What keyword K, whose value is X, finds wrong with V in SCHEMA.
  (define (keyword doc schema k x v path depth)
    (define (at msg) (list (s+ path ": " msg)))
    (define (sub s val p) (errors doc s val p (+ depth 1)))
    (cond
     ((string=? k "$ref")
      (let ((target (resolve-ref doc x)))
        (if target (sub target v path) (at (s+ "$ref " (show x) " names nothing")))))
     ((string=? k "type")
      (let ((ts (if (vector? x) (vector->list x) (list x))))
        (cond ((not (for-all (lambda (t) (and (string? t) (member t type-names))) ts))
               (at (s+ "type " (show x) " names no type")))
              ((exists (lambda (t) (has-type? v t)) ts) '())
              (else (at (s+ "expected " (type-words ts) ", got " (kind v)))))))
     ((string=? k "properties")
      (if (json-object? v)
          (apply append (map (lambda (p)
                               (let ((m (assoc (car p) v)))
                                 (if m (sub (cdr p) (cdr m) (member-path path (car p))) '())))
                             x))
          '()))
     ((string=? k "required")
      (if (json-object? v)
          (apply append (map (lambda (name)
                               (if (assoc name v) '() (list (s+ (member-path path name) ": required, and missing"))))
                             (vector->list x)))
          '()))
     ((string=? k "additionalProperties")
      (if (json-object? v)
          (let* ((props (or (member-value schema "properties") '()))
                 (extra (filter (lambda (m) (not (assoc (car m) props))) v)))
            (cond ((eq? x #f)
                   (map (lambda (m) (s+ (member-path path (car m)) ": a member the schema does not allow")) extra))
                  (else (apply append (map (lambda (m) (sub x (cdr m) (member-path path (car m)))) extra)))))
          '()))
     ((string=? k "propertyNames")
      (if (json-object? v)
          (apply append (map (lambda (m) (sub x (car m) (s+ (member-path path (car m)) " (its name)"))) v))
          '()))
     ((string=? k "minProperties")
      (if (and (json-object? v) (< (length v) x))
          (at (s+ (number->string (length v)) " members, fewer than " (show x)))
          '()))
     ((string=? k "items")
      (if (vector? v)
          (let loop ((j 0) (acc '()))
            (if (= j (vector-length v))
                acc
                (loop (+ j 1) (append acc (sub x (vector-ref v j) (s+ path "[" (number->string j) "]"))))))
          '()))
     ((string=? k "enum")
      (if (exists (lambda (e) (json-equal? e v)) (vector->list x))
          '()
          (at (s+ (show v) " is not one of " (show x)))))
     ((string=? k "const")
      (if (json-equal? x v) '() (at (s+ (show v) " is not " (show x)))))
     ((string=? k "allOf")
      (apply append (map (lambda (s) (sub s v path)) (vector->list x))))
     ((string=? k "anyOf")
      (let ((results (map (lambda (s) (sub s v path)) (vector->list x))))
        (if (exists null? results)
            '()
            (cons (s+ path ": fits none of anyOf's " (number->string (length results)) " schemas")
                  (branches "anyOf" results)))))
     ((string=? k "oneOf")
      (let* ((results (map (lambda (s) (sub s v path)) (vector->list x)))
             (fits (length (filter null? results))))
        (cond ((= fits 1) '())
              ((= fits 0)
               (cons (s+ path ": fits none of oneOf's " (number->string (length results)) " schemas")
                     (branches "oneOf" results)))
              (else (at (s+ "fits " (number->string fits) " of oneOf's " (number->string (length results))
                            " schemas, not one"))))))
     ((string=? k "minItems")
      (if (and (vector? v) (< (vector-length v) x))
          (at (s+ (number->string (vector-length v)) " items, fewer than " (show x)))
          '()))
     ((string=? k "maxItems")
      (if (and (vector? v) (> (vector-length v) x))
          (at (s+ (number->string (vector-length v)) " items, more than " (show x)))
          '()))
     ((string=? k "minLength")
      (if (and (string? v) (< (string-length v) x))
          (at (s+ (number->string (string-length v)) " characters, fewer than " (show x)))
          '()))
     ((string=? k "maxLength")
      (if (and (string? v) (> (string-length v) x))
          (at (s+ (number->string (string-length v)) " characters, more than " (show x)))
          '()))
     ((string=? k "minimum")
      (if (and (number? v) (real? v) (< v x)) (at (s+ (show v) " is below the minimum " (show x))) '()))
     ((string=? k "maximum")
      (if (and (number? v) (real? v) (> v x)) (at (s+ (show v) " is above the maximum " (show x))) '()))
     ((string=? k "pattern")
      (let ((fault (pattern-fault x)))
        (cond (fault (at fault))
              ((and (string? v) (not (pattern-matches? x v)))
               (at (s+ (show v) " does not match the pattern " x)))
              (else '()))))
     ((string=? k "format")
      (let ((f (and (string? x) (assoc x formats))))
        (cond ((not f) (at (s+ "unknown format " (if (string? x) x (show x)))))
              ((and (string? v) (not ((cdr f) v))) (at (s+ (show v) " is no " x)))
              (else '()))))
     ((member k unchecked) '())
     (else (at (s+ "unknown keyword " k)))))

  ;;; Every schema of a document, walked for keywords

  ;; document-schemas : Json String -> (Listof (Pair String Json))
  ;; Each schema in J, at pointer PTR, with its pointer: each "schema"
  ;; member, and each entry of #/components/schemas. An example's members
  ;; are a body, not schemas: "example" and "examples" are not walked.
  (define (document-schemas j ptr)
    (cond ((vector? j)
           (let loop ((k 0) (acc '()))
             (if (= k (vector-length j))
                 acc
                 (loop (+ k 1) (append acc (document-schemas (vector-ref j k) (s+ ptr "/" (number->string k))))))))
          ((json-object? j)
           (apply append
                  (map (lambda (m)
                         (let ((p (s+ ptr "/" (pointer-escape (car m)))))
                           (cond ((member (car m) '("example" "examples")) '())
                                 ((string=? (car m) "schema") (list (cons p (cdr m))))
                                 ((and (string=? ptr "#/components") (string=? (car m) "schemas") (json-object? (cdr m)))
                                  (map (lambda (s) (cons (s+ p "/" (pointer-escape (car s))) (cdr s))) (cdr m)))
                                 (else (document-schemas (cdr m) p)))))
                       j)))
          (else '())))

  ;; walk-schema : Json String -> (Listof String)
  ;; SCHEMA's unknown keywords and types, and its subschemas', at PTR.
  (define (walk-schema s ptr)
    (cond ((boolean? s) '())
          ((not (json-object? s)) (list (s+ ptr ": a schema that is no object")))
          (else
           (apply append
                  (map (lambda (m)
                         (let ((k (car m)) (x (cdr m)) (p (s+ ptr "/" (pointer-escape (car m)))))
                           (cond ((not (or (member k checked) (member k unchecked)))
                                  (list (s+ ptr ": unknown keyword " k)))
                                 ((string=? k "type")
                                  (if (for-all (lambda (t) (and (string? t) (member t type-names)))
                                               (if (vector? x) (vector->list x) (list x)))
                                      '()
                                      (list (s+ p ": " (show x) " names no type"))))
                                 ((string=? k "pattern")
                                  (let ((fault (pattern-fault x))) (if fault (list (s+ p ": " fault)) '())))
                                 ((string=? k "format")
                                  (if (and (string? x) (assoc x formats))
                                      '()
                                      (list (s+ p ": unknown format " (if (string? x) x (show x))))))
                                 ((string=? k "properties")
                                  (if (json-object? x)
                                      (apply append (map (lambda (q) (walk-schema (cdr q) (s+ p "/" (pointer-escape (car q))))) x))
                                      (list (s+ p ": properties that are no object"))))
                                 ((member k '("additionalProperties" "propertyNames" "items")) (walk-schema x p))
                                 ((member k '("oneOf" "anyOf" "allOf"))
                                  (if (vector? x)
                                      (let loop ((j 0) (acc '()))
                                        (if (= j (vector-length x))
                                            acc
                                            (loop (+ j 1) (append acc (walk-schema (vector-ref x j) (s+ p "/" (number->string j)))))))
                                      (list (s+ p ": no array"))))
                                 (else '()))))
                       s)))))

  ;; schema-keywords-unknown : Json -> (Listof String)
  ;; Each keyword of a schema in DOCUMENT that schema-errors does not know,
  ;; each type that names no type, each format not read and each pattern
  ;; (openapi-pattern) does not read, as "POINTER: unknown keyword K", "POINTER: "T" names no
  ;; type" or "POINTER: the pattern P is not understood: why". The schemas
  ;; are each "schema" member and each entry of #/components/schemas, and
  ;; every schema inside them.
  (define (schema-keywords-unknown doc)
    (apply append (map (lambda (p) (walk-schema (cdr p) (car p))) (document-schemas doc "#"))))
)
