#!r6rs
;;; The OpenAPI suite (slice 13): docs/openapi.yaml, the API's description
;;; for tools, held to the build. The description is data, (openapi)'s
;;; openapi-document; scripts/openapi.sps prints it as (openapi-yaml)
;;; writes it, and `make check-openapi` holds the committed file to that
;;; text. This suite holds the data:
;;;
;;;   text       the document's YAML, read back by (openapi-yaml)'s
;;;              reader, is the document; awkward strings and keys as the
;;;              writer writes them; text outside the writer's subset
;;;              refused, and values JSON cannot hold
;;;   checker    (openapi-check)'s schema-errors on small schemas
;;;   itself     every $ref names something; no unknown schema keyword;
;;;              each operation an operationId (unique), a summary, a tag
;;;              the document declares and a link to a heading of
;;;              docs/api.md; every response a description, its content a
;;;              schema and an example; every example fits its schema
;;;   routes     described is served: each described route, asked with no
;;;              key, is answered by a route, not the router's own 404 or
;;;              405; served is described: the routes make-app hands the
;;;              router, listed by circuit's routes-table, less the
;;;              described, are not-yet-described
;;;   codes      every code a response names is (techo errors)'s, at that
;;;              status; the codes no response names are
;;;              codes-not-yet-described; each problem example is the body
;;;              (techo errors) makes
;;;   answers    real answers of the whole app (make-app inside
;;;              wrap-server, a seeded file, a fresh one each case), each
;;;              held by one checker: the status is listed, the content
;;;              type described, the body fits its schema, each header
;;;              marked required is there, and no watched header is sent
;;;              that the response does not describe
;;;   requests   every request a case sends that the app did not answer 400
;;;              is one the description would send: each parameter fits
;;;              its schema, each header and query name is a parameter of
;;;              the operation (or in headers-sent-to-be-ignored), and a
;;;              2xx had every required parameter
;;;   patterns   (openapi-pattern) on each form the description uses, and
;;;              on forms it must refuse; each pattern at its edges, in
;;;              body-cases for a request body and edge-params for a
;;;              parameter
;;;   coverage   every status an operation lists is a case's, or in
;;;              statuses-not-exercised with its reason
;;;
;;; To describe a route: add its operation to (openapi)'s paths; take the
;;; route out of not-yet-described and its codes out of
;;; codes-not-yet-described; add answer-cases rows, one at least for each
;;; status it lists, or an entry in statuses-not-exercised. A path
;;; parameter needs a value in path-params.
;;;
;;; Everything that can raise is computed under `attempt`, and a raise
;;; comes out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (only (jsonparse easy) json->string)
        (http-support)
        (openapi-pattern)
        (only (techo errors) error-codes error-status error-message status-phrase)
        (only (techo keys) key-secret)
        (only (techo auth) key-hash)
        (only (techo store) insert-account! insert-key!)
        (only (techo app) make-app app-routes wrap-server)
        (only (circuit router) routes-table)
        (only (techo routes) make-login-kit)
        (only (techo limiter) make-limiter)
        (only (techo doorway) &db-unavailable)
        (only (techo node-store) restore-mark)
        (only (techo feed) mark->string)
        (only (circuit http-server) &deadline-passed)
        (openapi)
        (openapi-yaml)
        (openapi-check))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (memq (test-result-kind r) '(fail xpass))
        (let ((out (current-output-port)))
          (put-string out "  expected: ") (write (test-result-ref r 'expected-value) out) (newline out)
          (put-string out "  actual:   ") (write (test-result-ref r 'actual-value) out) (newline out)
          (flush-output-port out))))))

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (s+ . xs) (apply string-append xs))

;; in-order : (A -> B) (Listof A) -> (Listof B)     F of each, left to right (Chez's map is not)
(define (in-order f xs)
  (if (null? xs) '() (let ((v (f (car xs)))) (cons v (in-order f (cdr xs))))))

;;; JSON, as (jsonparse easy) holds it

;; json-object? : Any -> Boolean     an alist with string keys; '() is {}
(define (json-object? j)
  (and (list? j) (for-all (lambda (m) (and (pair? m) (string? (car m)))) j)))

;; member-of : Json String -> Json     object J's member NAME, or 'absent
(define (member-of j name)
  (let ((m (and (json-object? j) (assoc name j)))) (if m (cdr m) 'absent)))

;; deref : Json -> Json     J, or what its $ref names, until no $ref is left
(define (deref j)
  (let loop ((j j) (n 0))
    (let ((r (member-of j "$ref")))
      (if (and (string? r) (< n 16))
          (loop (or (resolve-ref openapi-document r) 'unresolved) (+ n 1))
          j))))

(define http-methods '("get" "put" "post" "delete" "options" "head" "patch" "trace"))

;; operations : -> (Listof (List String String Json))     method, path, operation, in order
(define (operations)
  (apply append
         (map (lambda (p)
                (map (lambda (m) (list (car m) (car p) (cdr m)))
                     (filter (lambda (m) (member (car m) http-methods)) (cdr p))))
              (member-of openapi-document "paths"))))

(define (op-label o) (s+ (string-upcase (car o)) " " (cadr o)))
(define (op-of o) (caddr o))

;; responses-of : Operation -> (Listof (Pair String Json))     each status and its response, deref'd
(define (responses-of o)
  (let ((rs (member-of (op-of o) "responses")))
    (if (json-object? rs) (map (lambda (r) (cons (car r) (deref (cdr r)))) rs) '())))

(define (route-label r) (s+ (symbol->string (car r)) " " (cdr r)))

;; route<? : Route Route -> Boolean     by path, then method
(define (route<? a b)
  (or (string<? (cdr a) (cdr b))
      (and (string=? (cdr a) (cdr b)) (string<? (symbol->string (car a)) (symbol->string (car b))))))

;; read-text : String -> String     the file at PATH, as UTF-8
(define (read-text path)
  (let ((t (call-with-port (open-file-input-port path (file-options) (buffer-mode block)
                                                 (make-transcoder (utf-8-codec)))
             get-string-all)))
    (if (eof-object? t) "" t)))

;; split-on : String Char -> (Listof String)
(define (split-on s c)
  (let loop ((i 0) (start 0) (acc '()))
    (cond ((= i (string-length s)) (reverse (cons (substring s start i) acc)))
          ((char=? (string-ref s i) c) (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
          (else (loop (+ i 1) start acc)))))

(define (starts-with? s prefix)
  (and (>= (string-length s) (string-length prefix))
       (string=? (substring s 0 (string-length prefix)) prefix)))

(test-begin "openapi")

;;; ------------------------------------------------------------------
;;; The text

(define document-text (attempt (lambda () (yaml-write openapi-document))))

(test-equal "text: the document, written and read back, is the document"
  #t
  (attempt (lambda () (equal? (yaml-read document-text) openapi-document))))

(test-equal "text: the document's text ends in one newline, holds no tab, and no line ends in a space"
  '(#t #f #f #f)
  (attempt (lambda ()
             (let ((n (string-length document-text)))
               (list (and (> n 0) (char=? (string-ref document-text (- n 1)) #\newline))
                     (and (> n 1) (char=? (string-ref document-text (- n 2)) #\newline))
                     (contains? document-text "\t")
                     (contains? document-text " \n"))))))

;; String = (List Label String Text): a string, and the text of {"v": it}
(define string-cases
  (list (list "no" "no" "v: \"no\"\n")
        (list "1" "1" "v: \"1\"\n")
        (list "a date" "2026-12-06" "v: \"2026-12-06\"\n")
        (list "empty" "" "v: \"\"\n")
        (list "true" "true" "v: \"true\"\n")
        (list "a tilde" "~" "v: \"~\"\n")
        (list "-1" "-1" "v: \"-1\"\n")
        (list "[]" "[]" "v: \"[]\"\n")
        (list "with quotes" "say \"hi\"" "v: \"say \\\"hi\\\"\"\n")
        (list "with a backslash" "back\\slash" "v: \"back\\\\slash\"\n")
        (list "with a colon and a space" "a: b" "v: \"a: b\"\n")
        (list "with a leading #" "# not a comment" "v: \"# not a comment\"\n")
        (list "not ASCII" "na\xEF;ve, \x65E5;\x672C;, \x1F600;" "v: \"na\xEF;ve, \x65E5;\x672C;, \x1F600;\"\n")
        (list "with a tab" "tab\there" "v: \"tab\\there\"\n")
        (list "with controls, DEL, NEL, LS and a BOM"
              (string (integer->char 7) (integer->char #x7F) (integer->char #x85) (integer->char #x2028)
                      (integer->char #xFEFF))
              "v: \"\\u0007\\u007f\\u0085\\u2028\\ufeff\"\n")
        (list "of two lines, no final newline" "two\nlines" "v: |-\n  two\n  lines\n")
        (list "of two lines and a final newline" "two\nlines\n" "v: |\n  two\n  lines\n")
        (list "with an empty line and an indented one" "a\n\n  indented\nend" "v: |-\n  a\n\n    indented\n  end\n")
        (list "of lines, the first indented" " leading\nx" "v: \" leading\\nx\"\n")
        (list "of lines, one ending in a space" "trailing \nx" "v: \"trailing \\nx\"\n")
        (list "of lines ending in two newlines" "two\n\n" "v: \"two\\n\\n\"\n")
        (list "of one newline" "\n" "v: \"\\n\"\n")
        (list "of lines, with a tab" "a\n\tb" "v: \"a\\n\\tb\"\n")))

(for-each
 (lambda (c)
   (let ((label (car c)) (s (cadr c)) (text (caddr c)))
     (test-equal (s+ "text: a string " label ", as written") text
       (attempt (lambda () (yaml-write (list (cons "v" s))))))
     (test-equal (s+ "text: a string " label ", read back") s
       (attempt (lambda () (member-of (yaml-read text) "v"))))))
 string-cases)

;; Key = (List String Text): a key, and the text of {key: 1}
(define key-cases
  (list (list "a" "a: 1\n")
        (list "x-techo_1" "x-techo_1: 1\n")
        (list "_a" "_a: 1\n")
        (list "200" "\"200\": 1\n")
        (list "/v1/nodes/{id}" "\"/v1/nodes/{id}\": 1\n")
        (list "$ref" "\"$ref\": 1\n")
        (list "application/json" "\"application/json\": 1\n")
        (list "no" "\"no\": 1\n")
        (list "No" "\"No\": 1\n")
        (list "NULL" "\"NULL\": 1\n")
        (list "y" "\"y\": 1\n")
        (list "Off" "\"Off\": 1\n")
        (list "-a" "\"-a\": 1\n")
        (list "a b" "\"a b\": 1\n")
        (list "a:b" "\"a:b\": 1\n")
        (list "" "\"\": 1\n")
        (list "\xE9;" "\"\xE9;\": 1\n")
        (list "two\nlines" "\"two\\nlines\": 1\n")))

(for-each
 (lambda (c)
   (let ((k (car c)) (text (cadr c)))
     (test-equal (s+ "text: the key " (call-with-string-output-port (lambda (p) (write k p))) ", as written")
       text
       (attempt (lambda () (yaml-write (list (cons k 1))))))
     (test-equal (s+ "text: the key " (call-with-string-output-port (lambda (p) (write k p))) ", read back")
       (list (cons k 1))
       (attempt (lambda () (yaml-read text))))))
 key-cases)

(define nested-value
  (list (cons "empty array" (vector))
        (cons "empty object" '())
        (cons "nested" (list (cons "a" (vector (vector) '())) (cons "b" (list (cons "c" '())))))
        (cons "objects" (vector (list (cons "name" "x") (cons "in" (vector 1 2))) (list (cons "name" "y"))))
        (cons "arrays" (vector (vector 1 (vector)) (vector)))
        (cons "scalars" (vector #t #f 'null 0 -12 1.5 -0.25 1e21 (list (cons "m" "two\nlines"))))
        (cons "block" (vector "one\ntwo\n"))))

(define nested-text
  (s+ "\"empty array\": []\n"
      "\"empty object\": {}\n"
      "nested:\n"
      "  a:\n"
      "    - []\n"
      "    - {}\n"
      "  b:\n"
      "    c: {}\n"
      "objects:\n"
      "  - name: \"x\"\n"
      "    in:\n"
      "      - 1\n"
      "      - 2\n"
      "  - name: \"y\"\n"
      "arrays:\n"
      "  - - 1\n"
      "    - []\n"
      "  - []\n"
      "scalars:\n"
      "  - true\n"
      "  - false\n"
      "  - null\n"
      "  - 0\n"
      "  - -12\n"
      "  - 1.5\n"
      "  - -0.25\n"
      "  - 1e21\n"
      "  - m: |-\n"
      "      two\n"
      "      lines\n"
      "block:\n"
      "  - |\n"
      "    one\n"
      "    two\n"))

(test-equal "text: empty and nested arrays and objects, an array of objects, as written"
  nested-text
  (attempt (lambda () (yaml-write nested-value))))

(test-equal "text: empty and nested arrays and objects, an array of objects, read back"
  nested-value
  (attempt (lambda () (yaml-read nested-text))))

(test-equal "text: a top-level array, string and number, read back"
  (list (vector 1 "a") "two\nlines" 7 '() (vector))
  (attempt (lambda () (map (lambda (v) (yaml-read (yaml-write v)))
                           (list (vector 1 "a") "two\nlines" 7 '() (vector))))))

;; refusal : String -> (U (List String (Listof Any)) (List 'read Json) (List 'raised String))
;; What yaml-read raised on TEXT, as its message and irritants; 'read and
;; the value when it raised nothing.
(define (refusal text)
  (guard (e ((and (error? e) (who-condition? e) (eq? (condition-who e) 'yaml-read))
             (list (condition-message e) (condition-irritants e)))
            (#t (list 'raised (describe e))))
    (list 'read (yaml-read text))))

;; Refusal = (List Label Text (List Message Irritants))
(define refusal-cases
  (list (list "a tab" "a:\t1\n" '("a tab" (1)))
        (list "a tab inside a string" "a: \"x\ty\"\n" '("a tab" (1)))
        (list "a flow map with content" "a: {b: 1}\n" '("a value the writer never writes" (1 "{b: 1}")))
        (list "a flow sequence with content" "a: [1]\n" '("a value the writer never writes" (1 "[1]")))
        (list "an unquoted string" "a: hello\n" '("a value the writer never writes" (1 "hello")))
        (list "an unquoted yes" "a: yes\n" '("a value the writer never writes" (1 "yes")))
        (list "a duplicate key" "a: 1\nb: 2\na: 3\n" '("a key given twice" (3 "a")))
        (list "a duplicate key inside an item" "- a: 1\n  a: 2\n" '("a key given twice" (2 "a")))
        (list "no final newline" "a: 1" '("the text does not end with a newline" ()))
        (list "a line ending in a space" "a: 1 \nb: 2\n" '("a line that ends in a space" (1)))
        (list "a comment" "# note\na: 1\n" '("a value the writer never writes" (1 "# note")))
        (list "an indentation of three" "a:\n   b: 1\n" '("a key with no value" (1 "a")))
        (list "an empty line outside a block" "a: 1\n\nb: 2\n" '("an empty line outside a block" (2)))
        (list "a block scalar of one line" "a: |-\n  x\n" '("a block scalar the writer never writes" (1)))
        (list "a key quoted that the writer writes plain" "\"a\": 1\n" '("not as the writer writes it" ()))
        (list "an escape the writer never writes" "a: \"\\x41\"\n" '("an escape the writer never writes" (1 "\\x")))
        (list "an escaped surrogate" "a: \"\\ud800\"\n" '("an escaped surrogate" (1)))
        (list "a string with no closing quote" "a: \"x\n" '("a string with no closing quote" (1)))
        (list "a mapping and a sequence at one indentation" "a: 1\n- 2\n" '("a mapping and a sequence at one indentation" (2)))
        (list "a number JSON does not write" "a: 01\n" '("a value the writer never writes" (1 "01")))))

(for-each
 (lambda (c)
   (test-equal (s+ "text: the reader refuses " (car c)) (caddr c) (refusal (cadr c))))
 refusal-cases)

;; writer-refusal : Any -> (U String (List 'wrote String) (List 'raised String))
(define (writer-refusal v)
  (guard (e ((and (error? e) (who-condition? e) (eq? (condition-who e) 'yaml-write))
             (condition-message e))
            (#t (list 'raised (describe e))))
    (list 'wrote (yaml-write v))))

(test-equal "text: the writer refuses what JSON cannot hold, and a key given twice"
  '("not a JSON value" "not a JSON value" "a number JSON cannot hold" "a number JSON cannot hold"
    "a key given twice")
  (in-order writer-refusal
            (list (list (cons "a" (list "x" "y")))
                  'nope
                  (/ 1 2)
                  (list (cons "a" (/ 0. 0.)))
                  (list (cons "a" 1) (cons "a" 2)))))

;;; ------------------------------------------------------------------
;;; The checker

(define check-doc
  '(("components" . (("schemas" . (("Id" . (("type" . "string")))
                                   ("Wrapped" . (("$ref" . "#/components/schemas/Id")))))))
    ("paths" . (("/a" . 1)))))

;; Check = (List Label Schema Value (Listof String))
(define check-cases
  (list (list "a type that fits" '(("type" . "string")) "x" '())
        (list "a type that does not" '(("type" . "string")) 1 '("$: expected string, got integer"))
        (list "integer refuses 1.5" '(("type" . "integer")) 1.5 '("$: expected integer, got number"))
        (list "number takes an integer" '(("type" . "number")) 3 '())
        (list "boolean refuses null" '(("type" . "boolean")) 'null '("$: expected boolean, got null"))
        (list "object refuses an array" '(("type" . "object")) (vector) '("$: expected object, got array"))
        (list "{} is an object" '(("type" . "object")) '() '())
        (list "string or null takes null" '(("type" . #("string" "null"))) 'null '())
        (list "string or null refuses 1" '(("type" . #("string" "null"))) 1
              '("$: expected string or null, got integer"))
        (list "a required member missing" '(("type" . "object") ("required" . #("id" "name")))
              '(("id" . "x")) '("$.name: required, and missing"))
        (list "a path into members and items"
              '(("properties" . (("a" . (("items" . (("type" . "string"))))))))
              '(("a" . #("x" 2))) '("$.a[1]: expected string, got integer"))
        (list "additionalProperties false"
              '(("properties" . (("a" . ()))) ("additionalProperties" . #f))
              '(("a" . 1) ("b" . 2)) '("$.b: a member the schema does not allow"))
        (list "additionalProperties a schema"
              '(("properties" . (("a" . ()))) ("additionalProperties" . (("type" . "integer"))))
              '(("a" . "s") ("x" . "s")) '("$.x: expected integer, got string"))
        (list "an object is open by default"
              '(("properties" . (("a" . (("type" . "integer"))))))
              '(("a" . 1) ("b" . "extra")) '())
        (list "enum" '(("enum" . #("a" "b"))) "c" '("$: \"c\" is not one of [\"a\",\"b\"]"))
        (list "const" '(("const" . 401)) 400 '("$: 400 is not 401"))
        (list "oneOf, none fits" '(("oneOf" . #((("type" . "string")) (("type" . "integer"))))) #t
              '("$: fits none of oneOf's 2 schemas"
                "oneOf[0] $: expected string, got boolean"
                "oneOf[1] $: expected integer, got boolean"))
        (list "oneOf, two fit" '(("oneOf" . #((("type" . "number")) (("type" . "integer"))))) 1
              '("$: fits 2 of oneOf's 2 schemas, not one"))
        (list "oneOf, one fits" '(("oneOf" . #((("type" . "string")) (("type" . "integer"))))) 1 '())
        (list "anyOf, none fits" '(("anyOf" . #((("type" . "string")) (("type" . "null"))))) 1
              '("$: fits none of anyOf's 2 schemas"
                "anyOf[0] $: expected string, got integer"
                "anyOf[1] $: expected null, got integer"))
        (list "anyOf, two fit" '(("anyOf" . #((("type" . "number")) (("type" . "integer"))))) 1 '())
        (list "allOf" '(("allOf" . #((("type" . "object")) (("required" . #("a")))))) '()
              '("$.a: required, and missing"))
        (list "minItems" '(("minItems" . 1)) (vector) '("$: 0 items, fewer than 1"))
        (list "maxItems" '(("maxItems" . 1)) (vector 1 2) '("$: 2 items, more than 1"))
        (list "maxLength counts code points" '(("maxLength" . 1)) "\x1F600;" '())
        (list "minLength" '(("minLength" . 2)) "\xE9;" '("$: 1 characters, fewer than 2"))
        (list "maxLength" '(("maxLength" . 2)) "abc" '("$: 3 characters, more than 2"))
        (list "minimum" '(("minimum" . 0)) -1 '("$: -1 is below the minimum 0"))
        (list "maximum" '(("maximum" . 599)) 600 '("$: 600 is above the maximum 599"))
        (list "a $ref" '(("$ref" . "#/components/schemas/Wrapped")) 1 '("$: expected string, got integer"))
        (list "a $ref that names nothing" '(("$ref" . "#/components/schemas/Nope")) "x"
              '("$: $ref \"#/components/schemas/Nope\" names nothing"))
        (list "minProperties" '(("minProperties" . 1)) '() '("$: 0 members, fewer than 1"))
        (list "minProperties, met" '(("minProperties" . 1)) '(("a" . 1)) '())
        (list "propertyNames, each name as a string"
              '(("propertyNames" . (("maxLength" . 2)))) '(("ab" . 1) ("abc" . 2))
              '("$.abc (its name): 3 characters, more than 2"))
        (list "propertyNames, on what is no object" '(("propertyNames" . (("maxLength" . 0)))) "abc" '())
        (list "format uuid, met, in either case and any version"
              '(("format" . "uuid")) "0193A5c0-9000-4000-c000-00000000000f" '())
        (list "format uuid, not met" '(("format" . "uuid")) "0193a5c0-9000-4000-c000-00000000000"
              '("$: \"0193a5c0-9000-4000-c000-00000000000\" is no uuid"))
        (list "format uuid, on what is no string" '(("format" . "uuid")) 5 '())
        (list "format uri, met" '(("format" . "uri")) "mailto:ada@example.com" '())
        (list "format uri, not met: no scheme" '(("format" . "uri")) "example.com/a" '("$: \"example.com/a\" is no uri"))
        (list "format, one the checker does not read" '(("format" . "email")) "a@example.com" '("$: unknown format email"))
        (list "pattern, met" '(("pattern" . "^a[0-9]{2}$")) "a12" '())
        (list "pattern, not met" '(("pattern" . "^a[0-9]{2}$")) "a123"
              '("$: \"a123\" does not match the pattern ^a[0-9]{2}$"))
        (list "pattern, with no ^ and $, matches anywhere" '(("pattern" . "a")) "xax" '())
        (list "pattern, on what is no string" '(("pattern" . "^a$")) 5 '())
        (list "pattern, in a form the matcher does not know"
              '(("pattern" . "^.$")) "a" '("$: the pattern ^.$ is not understood: a form this does not know"))
        (list "an unknown keyword" '(("requried" . #("a"))) '() '("$: unknown keyword requried"))))

(for-each
 (lambda (c)
   (test-equal (s+ "checker: " (car c)) (cadddr c)
     (attempt (lambda () (schema-errors check-doc (cadr c) (caddr c))))))
 check-cases)

(test-equal "checker: resolve-ref unescapes ~1, and names nothing for a missing part"
  '(1 #f #f)
  (attempt (lambda () (list (resolve-ref check-doc "#/paths/~1a")
                            (resolve-ref check-doc "#/paths/a")
                            (resolve-ref check-doc "elsewhere.yaml#/a")))))

;; An example's own members are a body, not a schema: its "schema" member
;; is not walked.
(test-equal "checker: schema-keywords-unknown names each unknown keyword and type, in content and in components"
  '("#/paths/~1a/get/responses/200/content/application~1json/schema: unknown keyword requried"
    "#/components/schemas/A/properties/x: unknown keyword tpye"
    "#/components/schemas/A/properties/w/format: unknown format date"
    "#/components/schemas/A/properties/y/pattern: the pattern ^\\d$ is not understood: a \\ before a letter or a digit"
    "#/components/schemas/A/items/oneOf/0/type: \"strng\" names no type")
  (attempt (lambda ()
             (let* ((media (list (cons "schema" (list (cons "requried" (vector "a"))))
                                 (cons "example" (list (cons "schema" (list (cons "nope" 1)))))))
                    (get (list (cons "responses"
                                     (list (cons "200" (list (cons "content" (list (cons "application/json" media)))))))))
                    (a (list (cons "properties" (list (cons "x" (list (cons "tpye" "string")))
                                                   (cons "w" (list (cons "format" "date")))
                                                   (cons "v" (list (cons "format" "uri")))
                                                   (cons "y" (list (cons "pattern" "^\\d$")))
                                                   (cons "z" (list (cons "pattern" "^[0-9]$")))))
                             (cons "items" (list (cons "oneOf" (vector (list (cons "type" "strng")))))))))
               (schema-keywords-unknown
                (list (cons "paths" (list (cons "/a" (list (cons "get" get)))))
                      (cons "components" (list (cons "schemas" (list (cons "A" a)))))))))))

;;; ------------------------------------------------------------------
;;; Patterns: (openapi-pattern), which the checker asks

;; PatternCase = (List String String (U Boolean String))
;;   a pattern, a string, and whether it matches, or what is raised
(define pattern-cases
  '(("^a$" "a" #t) ("^a$" "ab" #f) ("a" "xax" #t)
    ("^[ -~]*/[ -~]*$" "text/org; charset=utf-8" #t) ("^[ -~]*/[ -~]*$" "text\torg/x" #f)
    ("^[0-7][0-9a-f]{15}$" "0123456789abcdef" #t) ("^[0-7][0-9a-f]{15}$" "8123456789abcdef" #f)
    ("^[0-7][0-9a-f]{15}$" "0123456789abcde" #f)
    ("^a(T[0-9]{2}(:[0-9]{2}Z)?)?$" "a" #t) ("^a(T[0-9]{2}(:[0-9]{2}Z)?)?$" "aT10" #t)
    ("^a(T[0-9]{2}(:[0-9]{2}Z)?)?$" "aT10:00Z" #t) ("^a(T[0-9]{2}(:[0-9]{2}Z)?)?$" "aT10:00" #f)
    ("^\"[1-9][0-9]{0,15}\"$" "\"7\"" #t) ("^\"[1-9][0-9]{0,15}\"$" "\"07\"" #f)
    ("^\"[1-9][0-9]{0,15}\"$" "\"12345678901234567\"" #f)
    ("^[A-Za-z0-9_-]+$" "a_b-C9" #t) ("^[A-Za-z0-9_-]+$" "" #f) ("^[A-Za-z0-9_-]+$" "a b" #f)
    ("^(null|[0-9]{2})$" "null" #t) ("^(null|[0-9]{2})$" "nul" #f) ("^(null|[0-9]{2})$" "12" #t)
    ("^a|b$" "ax" #t) ("^a|b$" "xa" #f) ("^a|b$" "xb" #t)
    ("^a{2,}$" "aaa" #t) ("^a{2,}$" "a" #f) ("^a*$" "" #t) ("^\\.$" "." #t) ("^\\.$" "a" #f)
    ("^.$" "a" "a form this does not know")
    ("^[^a]$" "b" "a class that starts with ^")
    ("^(?:a)$" "a" "a group that starts with ?")
    ("^\\d$" "1" "a \\ before a letter or a digit")
    ("^a*?$" "a" "a count after a count")
    ("^(a$" "a" "a group with no )")
    ("^a)$" "a" "a ) with no (")
    ("^[a$" "a" "a class with no ]")
    ("^a{2$" "aa" "a count with no }")
    ("^*$" "a" "a count with nothing to count")))

(for-each
 (lambda (c)
   (test-equal (s+ "pattern: " (car c) " and " (call-with-string-output-port (lambda (p) (write (cadr c) p))))
     (caddr c)
     (guard (e (#t (if (message-condition? e) (condition-message e) 'raised-something-else)))
       (pattern-matches? (car c) (cadr c)))))
 pattern-cases)

;; Every pattern the description uses, by a string it must take and one
;; it must refuse: the matcher reads each of them.
(test-equal "pattern: every pattern in the description is one the matcher reads"
  '()
  (attempt (lambda ()
             (let walk ((j openapi-document))
               (cond ((vector? j) (apply append (map walk (vector->list j))))
                     ((json-object? j)
                      (apply append
                             (map (lambda (m)
                                    (if (and (string=? (car m) "pattern") (string? (cdr m)))
                                        (guard (e (#t (list (cdr m)))) (pattern->sre (cdr m)) '())
                                        (walk (cdr m))))
                                  j)))
                     (else '()))))))

;;; ------------------------------------------------------------------
;;; Itself

;; refs-in : Json -> (Listof String)     every $ref's value, in order
(define (refs-in j)
  (cond ((vector? j) (apply append (map refs-in (vector->list j))))
        ((json-object? j)
         (apply append (map (lambda (m) (if (string=? (car m) "$ref") (list (cdr m)) (refs-in (cdr m)))) j)))
        (else '())))

(test-equal "itself: every $ref names something in the document"
  '(#t ())
  (attempt (lambda ()
             (let ((refs (refs-in openapi-document)))
               (list (pair? refs)
                     (filter (lambda (r) (not (and (string? r) (resolve-ref openapi-document r)))) refs))))))

(test-equal "itself: no schema keyword is unknown, and no type"
  '()
  (attempt (lambda () (schema-keywords-unknown openapi-document))))

(test-equal "itself: every operation has an operationId, none used twice"
  '()
  (attempt (lambda ()
             (let loop ((ops (operations)) (seen '()) (bad '()))
               (if (null? ops)
                   (reverse bad)
                   (let ((id (member-of (op-of (car ops)) "operationId")))
                     (cond ((not (and (string? id) (> (string-length id) 0)))
                            (loop (cdr ops) seen (cons (list (op-label (car ops)) 'no-id) bad)))
                           ((member id seen)
                            (loop (cdr ops) seen (cons (list (op-label (car ops)) id 'twice) bad)))
                           (else (loop (cdr ops) (cons id seen) bad)))))))))

(test-equal "itself: every operation has a summary"
  '()
  (attempt (lambda ()
             (map op-label
                  (filter (lambda (o) (let ((s (member-of (op-of o) "summary")))
                                        (not (and (string? s) (> (string-length s) 0)))))
                          (operations))))))

(test-equal "itself: every operation has a tag, and the document declares each tag"
  '()
  (attempt (lambda ()
             (let ((declared (map (lambda (t) (member-of t "name"))
                                  (vector->list (member-of openapi-document "tags")))))
               (filter (lambda (x) x)
                       (map (lambda (o)
                              (let ((tags (member-of (op-of o) "tags")))
                                (and (not (and (vector? tags) (> (vector-length tags) 0)
                                               (for-all (lambda (t) (member t declared)) (vector->list tags))))
                                     (list (op-label o) tags))))
                            (operations)))))))

;;; The guide's headings, as GitHub anchors them

(define guide-path "docs/api.md")
(define guide-base "https://github.com/Kiyomi-Computation-Systems/techo/blob/main/docs/api.md#")

;; headings : String -> (Listof String)
;; The text of each ATX heading (#, ##, ...) of markdown TEXT, outside
;; fenced code.
(define (headings text)
  (let loop ((lines (split-on text #\newline)) (fenced? #f) (acc '()))
    (if (null? lines)
        (reverse acc)
        (let ((l (car lines)))
          (cond ((or (starts-with? l "```") (starts-with? l "~~~")) (loop (cdr lines) (not fenced?) acc))
                (fenced? (loop (cdr lines) fenced? acc))
                ((let hashes ((i 0))
                   (cond ((and (< i (string-length l)) (char=? (string-ref l i) #\#) (< i 6)) (hashes (+ i 1)))
                         ((and (> i 0) (< i (string-length l)) (char=? (string-ref l i) #\space)) (+ i 1))
                         (else #f)))
                 => (lambda (start) (loop (cdr lines) fenced? (cons (substring l start (string-length l)) acc))))
                (else (loop (cdr lines) fenced? acc)))))))

;; github-anchor : String -> String
;; GitHub's anchor of a heading's TEXT: its code spans' backticks dropped,
;; lower case, every character but a letter, a digit, a space, a hyphen and
;; an underscore dropped, then each space a hyphen.
(define (github-anchor text)
  (list->string
   (map (lambda (c) (if (char=? c #\space) #\- c))
        (filter (lambda (c) (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\space #\- #\_))))
                (string->list (string-downcase text))))))

;; anchors : (Listof String) -> (Listof String)
;; Each heading's anchor; a second heading with one anchor gets -1, a
;; third -2, as GitHub numbers them.
(define (anchors texts)
  (let loop ((texts texts) (seen '()) (acc '()))
    (if (null? texts)
        (reverse acc)
        (let* ((a (github-anchor (car texts)))
               (n (length (filter (lambda (s) (string=? s a)) seen)))
               (a* (if (= n 0) a (s+ a "-" (number->string n)))))
          (loop (cdr texts) (cons a seen) (cons a* acc))))))

(define guide-anchors (attempt (lambda () (anchors (headings (read-text guide-path))))))

(test-equal "itself: GitHub's anchors of headings like the guide's"
  '("x" "get-v1account" "put-v1nodesid-make-a-node" "dates-and-times-you-set-a-when" "errors" "errors-1"
    "ask-what-a-tag-would-be-stored-as")
  (attempt (lambda ()
             (anchors (headings (s+ "# x\n```sh\n# not a heading\n```\n"
                                    "### `GET /v1/account`\n"
                                    "### `PUT /v1/nodes/{id}`: make a node\n"
                                    "#### Dates and times you set: a When\n"
                                    "## Errors\n#### Errors\n"
                                    "#### Ask what a tag would be stored as\n"
                                    "####### seven is no heading\n#nospace\n"))))))

;; guide-links : String -> (Listof String)     each "](#anchor)" link's anchor in TEXT
(define (guide-links text)
  (let loop ((i 0) (acc '()))
    (let ((at (let find ((j i))
                (cond ((> (+ j 3) (string-length text)) #f)
                      ((string=? (substring text j (+ j 3)) "](#") j)
                      (else (find (+ j 1)))))))
      (if (not at)
          (reverse acc)
          (let close ((k (+ at 3)))
            (cond ((= k (string-length text)) (reverse acc))
                  ((char=? (string-ref text k) #\)) (loop k (cons (substring text (+ at 3) k) acc)))
                  (else (close (+ k 1)))))))))

;; The guide's own links were written against GitHub: each anchor they
;; name is one this suite computes, so its anchors are GitHub's.
(test-equal "itself: every #link inside the guide names a heading's anchor, as computed here"
  '(#t ())
  (attempt (lambda ()
             (let ((links (guide-links (read-text guide-path))))
               (list (> (length links) 5)
                     (filter (lambda (a) (not (member a guide-anchors))) links))))))

(test-equal "itself: every operation links to its section of the guide, a heading of docs/api.md"
  '()
  (attempt (lambda ()
             (filter (lambda (x) x)
                     (map (lambda (o)
                            (let ((url (member-of (member-of (op-of o) "externalDocs") "url")))
                              (and (not (and (string? url) (starts-with? url guide-base)
                                             (member (substring url (string-length guide-base) (string-length url))
                                                     guide-anchors)))
                                   (list (op-label o) url))))
                          (operations))))))

;; strings-in : Json -> (Listof String)     every string value in J, an example's too
(define (strings-in j)
  (cond ((string? j) (list j))
        ((vector? j) (apply append (map strings-in (vector->list j))))
        ((json-object? j) (apply append (map (lambda (m) (strings-in (cdr m))) j)))
        (else '())))

;; guide-anchors-in : String -> (Listof String)     each anchor of a link to the guide in TEXT
(define (guide-anchors-in text)
  (let loop ((i 0) (acc '()))
    (let ((at (let find-at ((j i))
                (cond ((> (+ j (string-length guide-base)) (string-length text)) #f)
                      ((string=? (substring text j (+ j (string-length guide-base))) guide-base) j)
                      (else (find-at (+ j 1)))))))
      (if (not at)
          (reverse acc)
          (let ((start (+ at (string-length guide-base))))
            (let close ((k start))
              (if (or (= k (string-length text)) (memv (string-ref text k) '(#\) #\" #\space #\newline)))
                  (loop k (cons (substring text start k) acc))
                  (close (+ k 1)))))))))

(test-equal "itself: every link to the guide, in a description or a url, names a heading of docs/api.md"
  '(#t ())
  (attempt (lambda ()
             (let ((anchors (apply append (map guide-anchors-in (strings-in openapi-document)))))
               (list (> (length anchors) (length (operations)))
                     (filter (lambda (a) (not (member a guide-anchors))) anchors))))))

(test-equal "itself: every response has a description, and each of its contents a schema and an example"
  '()
  (attempt (lambda ()
             (apply append
                    (map (lambda (o)
                           (apply append
                                  (map (lambda (r)
                                         (let ((resp (cdr r)) (at (s+ (op-label o) " " (car r))))
                                           (append
                                            (if (string? (member-of resp "description")) '() (list (list at 'no-description)))
                                            (let ((content (member-of resp "content")))
                                              (if (json-object? content)
                                                  (apply append
                                                         (map (lambda (m)
                                                                (append (if (eq? (member-of (cdr m) "schema") 'absent)
                                                                            (list (list at (car m) 'no-schema)) '())
                                                                        (if (eq? (member-of (cdr m) "example") 'absent)
                                                                            (list (list at (car m) 'no-example)) '())))
                                                              content))
                                                  '())))))
                                       (responses-of o))))
                         (operations))))))

;; example-200 : String -> Json     the 200's example of the operation named ID, or 'absent
(define (example-200 id)
  (let ((os (filter (lambda (o) (equal? (member-of (op-of o) "operationId") id)) (operations))))
    (if (null? os)
        'absent
        (let ((r (assoc "200" (responses-of (car os)))))
          (if r
              (member-of (member-of (member-of (cdr r) "content") "application/json") "example")
              'absent)))))

;; A route that changes a node's state or a Task's status shows, in its
;; example, where it leads: not one example shared by all of them.
(test-equal "itself: each state change's example shows the state its route leads to, each Task command's its status, and a reopened Task no closed"
  '(("archiveNode" "archived") ("unarchiveNode" "active") ("trashNode" "trashed") ("untrashNode" "active")
    ("markTaskDone" "DONE" #t) ("markTaskWontDo" "WONTDO" #t) ("reopenTask" "TODO" #f))
  (attempt (lambda ()
             (append
              (map (lambda (id) (list id (member-of (example-200 id) "state")))
                   '("archiveNode" "unarchiveNode" "trashNode" "untrashNode"))
              (map (lambda (id)
                     (let ((props (member-of (example-200 id) "props")))
                       (list id (member-of props "status") (number? (member-of props "closed")))))
                   '("markTaskDone" "markTaskWontDo" "reopenTask"))))))

;; example-errors : Json String -> (Listof String)
;; Every example in J against its own schema: an object's "example" beside
;; its "schema" (media types, parameters, headers), each value of its
;; "examples" object beside a "schema", and each item of a schema's
;; "examples" array against that schema. The count of examples checked
;; comes first.
(define (example-errors j ptr)
  (cond ((vector? j)
         (let loop ((k 0) (count 0) (errs '()))
           (if (= k (vector-length j))
               (cons count errs)
               (let ((r (example-errors (vector-ref j k) (s+ ptr "/" (number->string k)))))
                 (loop (+ k 1) (+ count (car r)) (append errs (cdr r)))))))
        ((json-object? j)
         (let* ((schema (member-of j "schema"))
                (example (member-of j "example"))
                (examples (member-of j "examples"))
                (fit (lambda (at s v) (map (lambda (e) (s+ at ": " e)) (schema-errors openapi-document s v))))
                (own (append
                      (if (and (not (eq? schema 'absent)) (not (eq? example 'absent)))
                          (list (fit (s+ ptr "/example") schema example))
                          '())
                      (if (and (not (eq? schema 'absent)) (json-object? examples))
                          (map (lambda (m) (fit (s+ ptr "/examples/" (car m)) schema (member-of (cdr m) "value")))
                               examples)
                          '())
                      (if (vector? examples)
                          (let loop ((k 0) (acc '()))
                            (if (= k (vector-length examples))
                                (reverse acc)
                                (loop (+ k 1) (cons (fit (s+ ptr "/examples/" (number->string k)) j
                                                         (vector-ref examples k))
                                                    acc))))
                          '())))
                (below (map (lambda (m) (example-errors (cdr m) (s+ ptr "/" (car m))))
                            (filter (lambda (m) (not (member (car m) '("example" "examples")))) j))))
           (cons (+ (length own) (apply + (map car below)))
                 (append (apply append own) (apply append (map cdr below))))))
        (else (cons 0 '()))))

(test-equal "itself: every example fits its own schema"
  '(#t ())
  (attempt (lambda ()
             (let ((r (example-errors openapi-document "#")))
               (list (> (car r) 0) (cdr r))))))

;;; ------------------------------------------------------------------
;;; The rig: the whole app, as the program builds it, on a seeded file

(define dir (fresh-dir "test-openapi"))

(define acct-a (make-bytevector 16 #xA1))
(define (kid n) (make-bytevector 16 n))
(define (secret-of n) (key-secret (make-bytevector 32 n)))
(define now0 1795515226123)

;; Account A, ada, whose password is the guide's, with key 1.
(define (seed! tx)
  (insert-account! tx acct-a "ada" "ada@example.com" "fake$correct horse battery" 1000)
  (insert-key! tx (kid 1) acct-a "laptop" (key-hash (secret-of 1)) 1100))

(define (key-h n) (bearer (secret-of n)))

;; A rig: CALL sends a request and answers what the client read; FAULT!
;; makes every job raise the condition given (#f: run it); STORE is the
;; file; BUSY! makes the login kit's hasher answer busy (#t) or not.
;; Sent = (List Symbol String (Listof Header) Natural)     method, target, headers, the answer's status
;; SENT answers each request sent so far, with its answer's status, in order.
(define-record-type rig (fields call fault! store busy! sent))

;; with-rig : String (Rig -> A) -> A
;; A fresh seeded file NAME, and make-app on it inside wrap-server, as the
;; program serves it, with a login kit whose hash of a password P is
;; "fake$P", and whose verify answers busy once BUSY! is told so; the wall
;; clock fixed at now0. What a request writes on the output port
;; (wrap-catch's line for a 500) is dropped.
(define (with-rig name body)
  (let ((s (open-test-store dir name))
        (fault #f)
        (busy #f)
        (log '()))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-write s seed!)
        (let* ((faulty (lambda (run) (lambda (job) (if fault (raise fault) (run job)))))
               (clock (step-clock 0 1))
               (ids (byte-sequence))
               (kit (make-login-kit (lambda (stored pw)
                                      (cond (busy 'busy)
                                            ((and stored (string=? stored (s+ "fake$" pw))) 'matched)
                                            (else 'unmatched)))
                                    (lambda () 'hashed)
                                    (lambda (pw) (s+ "fake$" pw))
                                    (lambda (h) #f)
                                    (make-limiter) 0 (lambda () (ids 16)) (lambda (l) #f)))
               (h (wrap-server (make-app (faulty (store-reader s)) (faulty (store-writer s))
                                         (lambda () now0) (byte-sequence) clock kit)
                               (lambda (l) #f) 10000 clock)))
          (body (make-rig (lambda (method target headers text)
                            (let-values (((a out) (capture-output
                                                   (lambda () (exchange h method target headers text)))))
                              (set! log (cons (list method target headers (answer-status a)) log))
                              a))
                          (lambda (c) (set! fault c))
                          s
                          (lambda (b) (set! busy b))
                          (lambda () (reverse log))))))
      (lambda () (close-test-store! s)))))

;; send : Rig Symbol String (Listof Header) [(U String #f)] -> Answer
(define (send g method target headers . text)
  ((rig-call g) method target headers (if (null? text) #f (car text))))

;;; ------------------------------------------------------------------
;;; Routes: described is served

;; path-params : (Listof (Pair String String))     a plausible value for each path parameter
(define path-params
  '(("id" . "0190b3a4-5c6d-7e8f-9a0b-000000000001")
    ("n" . "1")
    ("type" . "mentions")
    ("target" . "0190b3a4-5c6d-7e8f-9a0b-000000000002")))

;; fill-path : String -> String     PATH, each {name} path-params' value; raises on a name it lacks
(define (fill-path path)
  (let loop ((parts (split-on path #\/)) (acc '()))
    (if (null? parts)
        (let ((ps (reverse acc)))
          (fold-left (lambda (out p) (s+ out "/" p)) (car ps) (cdr ps)))
        (let ((p (car parts)))
          (if (and (> (string-length p) 1) (char=? (string-ref p 0) #\{))
              (let* ((name (substring p 1 (- (string-length p) 1)))
                     (v (assoc name path-params)))
                (unless v (error 'fill-path "no value in path-params for the parameter" name))
                (loop (cdr parts) (cons (cdr v) acc)))
              (loop (cdr parts) (cons p acc)))))))

;; probe : Rig Symbol String -> (U 'served (List 'router-404) (List 'router-405 (U String #f)))
;; What the app answers METHOD on PATH, its parameters filled, with no key.
;; The router's own answers: a 405 with Allow (the path is a route's, the
;; method none of its), and a 404 that shows no Techo-Mark (no route has
;; the path). A route's own 404 is made in a job and shows the file's mark;
;; and with no key a route answers 401 before it looks anything up. Any
;; other answer is a route's: 'served.
(define (probe g method path)
  (let ((a (send g method (fill-path path) '())))
    (cond ((= (answer-status a) 405) (list 'router-405 (answer-header a "allow")))
          ((and (= (answer-status a) 404) (not (answer-header a "techo-mark"))) (list 'router-404))
          (else 'served))))

(test-equal "routes: the probe sees the router's own 404 and 405"
  '((router-404) (router-405 "GET, HEAD"))
  (attempt (lambda ()
             (with-rig "probe.db"
               (lambda (g)
                 (in-order (lambda (r) (probe g (car r) (cdr r)))
                           '((GET . "/v1/openapi-no-such-route") (DELETE . "/v1/account"))))))))

(define route-probes
  (attempt (lambda ()
             (with-rig "routes.db"
               (lambda (g)
                 (in-order (lambda (r) (cons r (attempt (lambda () (probe g (car r) (cdr r))))))
                           openapi-routes))))))

(for-each
 (lambda (r)
   (test-equal (s+ "routes: described is served: " (route-label r))
     'served
     (let ((hit (and (list? route-probes) (assoc r route-probes))))
       (if hit (cdr hit) route-probes))))
 openapi-routes)

;;; Routes: served is described

;; Every route make-app serves, asked of circuit: app-routes is the list
;; make-app hands make-router, and routes-table lists it as data, each
;; ("/path/:x" name (METHOD ...)), or ("/path" #f mount) for a mount. No
;; handler is called here, so the runners and the kit's parts are stubs.
;; A mount is listed as (mount . "/path"): the description has no such
;; route, so one would fail the test below until it is described by hand.

;; template : String -> String     a router path, each :name as {name}
(define (template path)
  (let loop ((parts (split-on path #\/)) (out #f))
    (if (null? parts)
        out
        (let* ((p (car parts))
               (p (if (and (> (string-length p) 1) (char=? (string-ref p 0) #\:))
                      (s+ "{" (substring p 1 (string-length p)) "}")
                      p)))
          (loop (cdr parts) (if out (s+ out "/" p) p))))))

;; served-routes : (Listof (Pair Symbol String))     (METHOD . "/path/{x}"), in the router's order
(define served-routes
  (attempt
   (lambda ()
     (let* ((stub (lambda args #f))
            (kit (make-login-kit stub stub stub stub (make-limiter) 0 stub stub)))
       (apply append
              (map (lambda (row)
                     (let ((path (template (car row))) (methods (caddr row)))
                       (if (pair? methods)
                           (map (lambda (m) (cons m path)) methods)
                           (list (cons 'mount path)))))
                   (routes-table (app-routes stub stub stub stub stub kit))))))))

(test-assert "routes: the router's table is read: it lists GET /health and POST /v1/login, and no route twice"
  (attempt (lambda ()
             (and (list? served-routes)
                  (member '(GET . "/health") served-routes)
                  (member '(POST . "/v1/login") served-routes)
                  (for-all (lambda (r) (= 1 (length (filter (lambda (x) (equal? x r)) served-routes)))) served-routes)
                  #t))))

;; not-yet-described : (Listof Route)
;; The routes the router serves that the document does not describe yet:
;; none. HEAD is the router's own on every GET route, and not described
;; (the guide does not promise it); routes-table lists the methods as
;; given, which name no HEAD.
(define not-yet-described '())

(define not-yet-described-sorted (attempt (lambda () (list-sort route<? not-yet-described))))

;; The exact half the probe cannot give (the review's S3): a described
;; path that a parameter route happens to answer, /v1/nodes/search say, is
;; not the router's 404, and would pass the probe.
(test-equal "routes: described is served, exactly: every described route and method is in the router's table"
  '()
  (attempt (lambda () (filter (lambda (r) (not (member r served-routes))) openapi-routes))))

;; The review's B1: a parameter's schema must take what the guide tells a
;; client to send. The feed's cursor is opaque: 64 characters today, 48
;; from an older Techo (it is sent, and answered 410), up to 255 later.
(test-equal "params: listChanges' after takes a cursor of today's 64 characters, an older Techo's 48, and one of 255"
  '(() () ())
  (attempt
   (lambda ()
     (let ((schema (member-of (resolve-ref openapi-document "#/components/parameters/ChangesAfter") "schema")))
       (map (lambda (n) (schema-errors openapi-document schema (make-string n #\0))) '(64 48 255))))))

(test-equal "routes: served is described: every route and method the router serves is described, or not yet"
  not-yet-described-sorted
  (attempt (lambda ()
             (list-sort route<? (filter (lambda (r) (not (member r openapi-routes))) served-routes)))))

;;; ------------------------------------------------------------------
;;; Error codes

;; codes-in-schema : Json (Listof String) -> (Listof String)
;; The codes a problem schema names: its code member's enum and const,
;; through $ref (each once) and allOf, oneOf and anyOf.
(define (codes-in-schema s seen)
  (if (not (json-object? s))
      '()
      (append
       (let ((r (member-of s "$ref")))
         (if (and (string? r) (not (member r seen)))
             (codes-in-schema (resolve-ref openapi-document r) (cons r seen))
             '()))
       (let ((code (member-of (member-of s "properties") "code")))
         (append (let ((e (member-of code "enum"))) (if (vector? e) (vector->list e) '()))
                 (let ((c (member-of code "const"))) (if (string? c) (list c) '()))))
       (apply append
              (map (lambda (k)
                     (let ((xs (member-of s k)))
                       (if (vector? xs) (apply append (map (lambda (x) (codes-in-schema x seen)) (vector->list xs))) '())))
                   '("allOf" "oneOf" "anyOf"))))))

;; named-codes : -> (Listof (List String String String))     operation, status, code
(define (named-codes)
  (apply append
         (map (lambda (o)
                (apply append
                       (map (lambda (r)
                              (let ((content (member-of (cdr r) "content")))
                                (map (lambda (code) (list (op-label o) (car r) code))
                                     (if (json-object? content)
                                         (apply append (map (lambda (m) (codes-in-schema (member-of (cdr m) "schema") '()))
                                                            content))
                                         '()))))
                            (responses-of o))))
              (operations))))

(test-equal "codes: every code an operation names is (techo errors)'s, at that status"
  '()
  (attempt (lambda ()
             (filter (lambda (x)
                       (let ((sym (and (string? (caddr x)) (string->symbol (caddr x)))))
                         (not (and sym (memq sym error-codes)
                                   (eqv? (error-status sym) (string->number (cadr x)))))))
                     (named-codes)))))

;; codes-not-yet-described : (Listof String)
;; (techo errors)' codes no operation's response names, each because no
;; described operation can answer it:
;;   method_not_allowed  the router's own 405, for a method no route of the
;;                       path has: never an operation's answer
;;   error               the fallback for a status with no code of its own;
;;                       no route answers one of itself. A body the server
;;                       fails with such a status (a 408 for one that
;;                       stalls) could reach a route's read; the suite
;;                       cannot stall a body, and the guide names none.
(define codes-not-yet-described
  '("method_not_allowed" "error"))

(define codes-not-yet-described-sorted (attempt (lambda () (list-sort string<? codes-not-yet-described))))

(test-equal "codes: every code of (techo errors) is named by a response, or not yet"
  codes-not-yet-described-sorted
  (attempt (lambda ()
             (let ((named (map caddr (named-codes))))
               (list-sort string<? (filter (lambda (c) (not (member c named)))
                                           (map symbol->string error-codes)))))))

(test-equal "codes: every problem example is the body (techo errors) makes for its code"
  '(#t ())
  (attempt (lambda ()
             (let ((seen 0) (bad '()))
               (for-each
                (lambda (o)
                  (for-each
                   (lambda (r)
                     (let ((ex (member-of (member-of (member-of (cdr r) "content") "application/problem+json")
                                          "example")))
                       (unless (eq? ex 'absent)
                         (set! seen (+ seen 1))
                         (let* ((status (string->number (car r)))
                                (code (member-of ex "code"))
                                (sym (and (string? code) (string->symbol code)))
                                (made (and sym (memq sym error-codes) (error-status sym)
                                           (list (cons "type" "about:blank")
                                                 (cons "title" (status-phrase status))
                                                 (cons "status" status)
                                                 (cons "code" code)
                                                 (cons "detail" (error-message sym))))))
                           (unless (equal? ex made)
                             (set! bad (cons (list (op-label o) (car r) ex) bad)))))))
                   (responses-of o)))
                (operations))
               (list (> seen 0) (reverse bad))))))

;;; ------------------------------------------------------------------
;;; Answers: real answers against the description

;; Headers a response must describe when the answer carries them.
(define watched-headers
  '("etag" "techo-mark" "techo-request-id" "techo-replayed" "cache-control" "retry-after"
    "www-authenticate" "allow" "location"))

;; media-type : Answer -> (U String #f)     its Content-Type's type, lower case, no parameters
(define (media-type a)
  (let ((v (answer-header a "content-type")))
    (and v (string-downcase
            (let ((t (car (split-on v #\;))))
              (let trim ((e (string-length t)))
                (if (and (> e 0) (char=? (string-ref t (- e 1)) #\space)) (trim (- e 1)) (substring t 0 e))))))))

;; answer-problems : String Natural Answer -> (Listof String)
;; What is wrong with A as an answer of operation OP-ID that a case
;; expects to be STATUS: the status, then the response the operation lists
;; for it: its content type, its body against the schema, each header it
;; marks required, and each watched header A sends that it does not
;; describe. Empty when A is as described.
(define (answer-problems op-id status a)
  (let ((o (find (lambda (o) (equal? (member-of (op-of o) "operationId") op-id)) (operations))))
    (cond
     ((not o) (list (s+ "no operation " op-id)))
     ((not (= (answer-status a) status))
      (list (s+ "answered " (number->string (answer-status a)) ", not " (number->string status) ": "
                (answer-body a))))
     (else
      (let ((resp (deref (member-of (member-of (op-of o) "responses") (number->string status)))))
        (if (not (json-object? resp))
            (list (s+ (op-label o) " lists no " (number->string status)))
            (append
             (let ((content (member-of resp "content")))
               (if (eq? content 'absent)
                   (if (string=? (answer-body a) "") '() (list "a body, where the response describes none"))
                   (let* ((type (media-type a))
                          (media (if type (member-of content type) 'absent)))
                     (if (eq? media 'absent)
                         (list (s+ "content type " (or type "none") " is not described"))
                         (map (lambda (e) (s+ "body: " e))
                              (schema-errors openapi-document (member-of media "schema") (answer-json a)))))))
             (let* ((headers (let ((h (member-of resp "headers"))) (if (json-object? h) h '())))
                    (described (map (lambda (h) (string-downcase (car h))) headers)))
               (append
                (apply append
                       (map (lambda (h)
                              (if (and (eq? (member-of (deref (cdr h)) "required") #t)
                                       (not (answer-header a (car h))))
                                  (list (s+ "header " (car h) " is missing"))
                                  '()))
                            headers))
                ;; a described header that is sent fits its schema: an
                ;; integer schema reads the text as a number (the review's S4)
                (apply append
                       (map (lambda (h)
                              (let ((sent (answer-header a (car h)))
                                    (schema (member-of (deref (cdr h)) "schema")))
                                (if (and sent (not (eq? schema 'absent)))
                                    (map (lambda (e) (s+ "header " (car h) ": " e))
                                         (schema-errors openapi-document schema
                                                        (let ((n (and (equal? (member-of (deref schema) "type") "integer")
                                                                      (string->number sent))))
                                                          (or n sent))))
                                    '())))
                            headers))
                (apply append
                       (map (lambda (w)
                              (if (and (answer-header a w) (not (member w described)))
                                  (list (s+ "header " w " is sent, and not described"))
                                  '()))
                            watched-headers)))))))))))

(define (condition-of rtd . fields)
  (apply (record-constructor (make-record-constructor-descriptor rtd #f #f)) fields))

;; The faults a job can meet, as the stack meets them: any raise (a 500),
;; the database unavailable (a 503), the request's deadline (a 504).
(define (a-failure) (condition (make-error) (make-message-condition "a stand-in for a failed job")))
(define (db-unavailable) (condition-of (record-type-descriptor &db-unavailable) 'busy #f #f))
(define (deadline) (condition-of (record-type-descriptor &deadline-passed)))

;;; ------------------------------------------------------------------
;;; Requests: what the app takes, the description takes

;; percent-decode : String -> String     each %XX a byte, the bytes as UTF-8
(define (percent-decode s)
  (let loop ((cs (string->list s)) (acc '()))
    (cond ((null? cs) (utf8->string (u8-list->bytevector (reverse acc))))
          ((and (char=? (car cs) #\%) (pair? (cdr cs)) (pair? (cddr cs))
                (string->number (string (cadr cs) (caddr cs)) 16))
           => (lambda (b) (loop (cdddr cs) (cons b acc))))
          (else (loop (cdr cs) (append (reverse (bytevector->u8-list (string->utf8 (string (car cs))))) acc))))))

;; join : (Listof String) String -> String     PARTS, with SEP between
(define (join parts sep)
  (if (null? parts) "" (fold-left (lambda (out p) (s+ out sep p)) (car parts) (cdr parts))))

;; target-parts : String -> (Pair String (Listof (Pair String String)))
;; A request target's path, and its query's pairs, decoded, in order.
(define (target-parts target)
  (let* ((halves (split-on target #\?))
         (query (join (cdr halves) "?")))
    (cons (car halves)
          (if (string=? query "")
              '()
              (map (lambda (pair)
                     (let ((kv (split-on pair #\=)))
                       (cons (percent-decode (car kv)) (percent-decode (join (cdr kv) "=")))))
                   (split-on query #\&))))))

;; path-bindings : String String -> (U (Listof (Pair String String)) #f)
;; Each {name} of TEMPLATE with PATH's part there; #f when PATH is not
;; TEMPLATE's.
(define (path-bindings template path)
  (let loop ((ts (split-on template #\/)) (ps (split-on path #\/)) (acc '()))
    (cond ((and (null? ts) (null? ps)) (reverse acc))
          ((or (null? ts) (null? ps)) #f)
          ((and (> (string-length (car ts)) 1) (char=? (string-ref (car ts) 0) #\{))
           (and (not (string=? (car ps) ""))
                (loop (cdr ts) (cdr ps)
                      (cons (cons (substring (car ts) 1 (- (string-length (car ts)) 1)) (percent-decode (car ps))) acc))))
          ((string=? (car ts) (car ps)) (loop (cdr ts) (cdr ps) acc))
          (else #f))))

;; operation-for : Symbol String -> (U (Pair Operation (Listof (Pair String String))) #f)
;; The operation METHOD on PATH is, with its path parameters' values; the
;; one with the fewest parameters when two fit (/v1/tags/rename is no
;; /v1/tags/{x}); #f when the description has none.
(define (operation-for method path)
  (let ((fits (filter cdr
                      (map (lambda (o) (cons o (and (string=? (car o) (string-downcase (symbol->string method)))
                                                    (path-bindings (cadr o) path))))
                           (operations)))))
    (and (pair? fits)
         (fold-left (lambda (best f) (if (< (length (cdr f)) (length (cdr best))) f best)) (car fits) (cdr fits)))))

;; Headers a request may carry that are no parameter: the key is the
;; security scheme's, the media type the request body's.
(define headers-not-parameters '("authorization" "content-type"))

;; request-problems : Sent -> (Listof String)
;; Where the description would not have sent a request the app took. A
;; request the app answered 400 it did not take, and one on no described
;; route is not the description's: neither is judged. For the rest:
;;   - each parameter sent fits its schema: a query or path value read as
;;     a number where the schema's type is integer, a query parameter's
;;     values as an array where its type is array;
;;   - each header and query name sent is a parameter of the operation;
;;   - when the answer is a 2xx, each required parameter was sent.
(define (request-problems sent)
  (let* ((method (car sent)) (parts (target-parts (cadr sent))) (headers (caddr sent)) (status (cadddr sent))
         (hit (and (not (= status 400)) (operation-for method (car parts)))))
    (if (not hit)
        '()
        (let* ((o (car hit))
               (params (let ((ps (member-of (op-of o) "parameters"))) (if (vector? ps) (map deref (vector->list ps)) '())))
               (named (lambda (in) (filter (lambda (p) (equal? (member-of p "in") in)) params)))
               (values-of (lambda (p)
                            (let ((name (member-of p "name")) (in (member-of p "in")))
                              (map cdr
                                   (cond ((string=? in "path") (filter (lambda (b) (string=? (car b) name)) (cdr hit)))
                                         ((string=? in "query") (filter (lambda (b) (string=? (car b) name)) (cdr parts)))
                                         ((string=? in "header")
                                          (filter (lambda (h) (string-ci=? (car h) name)) headers))
                                         (else '()))))))
               (label (s+ "request " (symbol->string method) " " (cadr sent) ": ")))
          (map (lambda (e) (s+ label e))
               (append
                (apply append
                       (map (lambda (p)
                              (let* ((vs (values-of p))
                                     (what (s+ (member-of p "in") " parameter " (member-of p "name")))
                                     (schema (member-of p "schema"))
                                     (type (member-of (deref schema) "type"))
                                     (read-as (lambda (text)
                                                (or (and (equal? type "integer") (string->number text)) text))))
                                (cond ((null? vs)
                                       (if (and (eq? (member-of p "required") #t) (<= 200 status 299))
                                           (list (s+ what " is required, and was not sent"))
                                           '()))
                                      ((equal? type "array")
                                       (map (lambda (e) (s+ what ": " e))
                                            (schema-errors openapi-document schema (list->vector vs))))
                                      ((pair? (cdr vs)) (list (s+ what " was sent " (number->string (length vs)) " times")))
                                      (else
                                       (map (lambda (e) (s+ what ": " e))
                                            (schema-errors openapi-document schema (read-as (car vs))))))))
                            params))
                (apply append
                       (map (lambda (h)
                              (if (or (member (string-downcase (car h)) headers-not-parameters)
                                      (exists (lambda (p) (string-ci=? (member-of p "name") (car h))) (named "header")))
                                  '()
                                  (list (s+ "header " (car h) " is sent, and is no parameter of " (op-label o)))))
                            headers))
                (apply append
                       (map (lambda (q)
                              (if (exists (lambda (p) (string=? (member-of p "name") (car q))) (named "query"))
                                  '()
                                  (list (s+ "query " (car q) " is sent, and is no parameter of " (op-label o)))))
                            (cdr parts)))))))))

;; RequestCase = (List String Sent (Listof String))
(define request-cases
  (let ((node "/v1/nodes/0190b3a4-5c6d-7e8f-9a0b-000000000001")
        (key (cons "Authorization" "Bearer x")))
    (list
     (list "a read with its key" (list 'GET node (list key) 200) '())
     (list "a route the description has none of" (list 'GET "/v1/nope?x=1" (list (cons "X-Odd" "1")) 200) '())
     (list "a request the app refused with 400" (list 'GET (s+ node "?nope=1") (list key (cons "If-Match" "7")) 400) '())
     (list "a header value outside its pattern"
           (list 'DELETE node (list key (cons "If-Match" "7")) 204)
           (list (s+ "request DELETE " node ": header parameter If-Match: $: \"7\" does not match the pattern "
                     "^\"[1-9][0-9]{0,15}\"$")))
     (list "a header name the operation has not, and one in other letters that it has"
           (list 'DELETE node (list key (cons "if-match" "\"7\"") (cons "If-Macth" "\"7\"")) 412)
           (list (s+ "request DELETE " node ": header If-Macth is sent, and is no parameter of DELETE /v1/nodes/{id}")))
     (list "a required header not sent, and a 2xx"
           (list 'DELETE node (list key) 204)
           (list (s+ "request DELETE " node ": header parameter If-Match is required, and was not sent")))
     (list "a required header not sent, and no 2xx" (list 'DELETE node (list key) 428) '())
     (list "a path id that is no v7, and a 404"
           (list 'GET "/v1/nodes/nope" (list key) 404)
           (list "request GET /v1/nodes/nope: path parameter id: $: \"nope\" is no uuid"
                 (s+ "request GET /v1/nodes/nope: path parameter id: $: \"nope\" does not match the pattern "
                     "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$")))
     (list "an integer in the query, read as a number" (list 'GET "/v1/nodes?limit=5" (list key) 200) '())
     (list "an integer in the query, out of range"
           (list 'GET "/v1/nodes?limit=0" (list key) 200)
           (list "request GET /v1/nodes?limit=0: query parameter limit: $: 0 is below the minimum 1"))
     (list "a query name the operation has not"
           (list 'GET "/v1/nodes?limt=5" (list key) 200)
           (list "request GET /v1/nodes?limt=5: query limt is sent, and is no parameter of GET /v1/nodes"))
     (list "a query parameter that is an array, sent twice, percent-encoded"
           (list 'GET "/v1/nodes?tag=a%20b&tag=c" (list key) 200) '())
     (list "a query parameter that is no array, sent twice"
           (list 'GET "/v1/nodes?limit=5&limit=6" (list key) 200)
           (list "request GET /v1/nodes?limit=5&limit=6: query parameter limit was sent 2 times"))
     (list "a cursor of an older Techo's 48 characters, and a 410"
           (list 'GET (s+ "/v1/changes?after=" (make-string 48 #\0)) (list key) 410) '())
     (list "the literal path, not the one with a parameter"
           (list 'POST "/v1/tags/rename" (list key (cons "Content-Type" "application/json")) 200) '()))))

(for-each
 (lambda (c)
   (test-equal (s+ "requests: " (car c)) (caddr c) (attempt (lambda () (request-problems (cadr c))))))
 request-cases)

(test-equal "requests: a target's path and its query, decoded"
  '("/v1/search" ("q" . "a b=c") ("kind" . "note") ("x" . ""))
  (attempt (lambda () (target-parts "/v1/search?q=a%20b%3Dc&kind=note&x"))))

;;; Requests, as the cases make them

;; hex12 : Natural -> String     N as twelve lower-case hex digits
(define (hex12 n)
  (let ((s (string-downcase (number->string n 16))))
    (s+ (make-string (- 12 (string-length s)) #\0) s)))

;; repeat : String Natural -> String     S, K times
(define (repeat s k) (if (= k 0) "" (s+ s (repeat s (- k 1)))))

;; nid-text : Natural -> String     node N's id, a UUID of version 7, lower case
(define (nid-text n) (s+ "0190b3a4-5c6d-7e8f-9a0b-" (hex12 n)))
(define (node-path n) (s+ "/v1/nodes/" (nid-text n)))
(define (link-path s type t) (s+ (node-path s) "/links/" type "/" (nid-text t)))

;; rid : Natural -> String     request ID K: a UUID of version 4, lower case
(define (rid k) (s+ "5f0c1d2e-3a4b-4c5d-8e6f-" (hex12 k)))

;; key-text : Natural -> String     key N's id, (kid N)'s 16 bytes, as a UUID
(define (key-text n)
  (let* ((h (string-downcase (number->string n 16)))
         (b (if (= (string-length h) 1) (s+ "0" h) h)))
    (s+ (repeat b 4) "-" (repeat b 2) "-" (repeat b 2) "-" (repeat b 2) "-" (repeat b 6))))

(define key1 (key-h 1))
(define json-ct (cons "Content-Type" "application/json"))
(define (if-match r) (cons "If-Match" (s+ "\"" (number->string r) "\"")))
(define if-none (cons "If-None-Match" "*"))
(define (rid-h k) (cons "Techo-Request-Id" (rid k)))

;; Two marks a file may hold; another-mark is one that is not M.
(define m1 #x5555666677778888)
(define m2 #x0123456789abcdef)
(define (another-mark m) (if (= m m2) m1 m2))

;; other-mark-h : Rig -> Header     a Techo-Mark of another history than the file's
(define (other-mark-h g)
  (cons "Techo-Mark" (mark->string (another-mark (run-read (rig-store g) restore-mark)))))

(define (json j) (json->string j))

;; content : String Json ... -> Json     a create's body of KIND, then MORE members
(define (content kind . more)
  (append (list (cons "kind" kind) (cons "title" "A title") (cons "body" "Some text")
                (cons "content_type" "text/plain"))
          more))

;; replacing : Json ... -> Json     a replace's body, then MORE members
(define (replacing . more)
  (append (list (cons "title" "Another title") (cons "body" "Other text") (cons "content_type" "text/plain")) more))

(define (in n) (cons "parent" (nid-text n)))
(define (props . members) (cons "props" members))

;; put! : Rig Natural Json Header... -> Answer     BODY as JSON to node N, with the key and HEADERS
(define (put! g n body . headers)
  (send g 'PUT (node-path n) (cons key1 (cons json-ct headers)) (json body)))

;; make! : Rig Natural String Json ... -> Answer     node N made, of KIND, with MORE members
(define (make! g n kind . more) (put! g n (apply content kind more) if-none))

;; get : Rig String Header... -> Answer     a GET of TARGET with the key
(define (get g target . headers) (send g 'GET target (cons key1 headers)))

;; posting : String -> (Rig Natural (Listof Header) -> Answer)     a POST to node N's WORD, no body
(define (posting word)
  (lambda (g n headers) (send g 'POST (s+ (node-path n) "/" word) headers)))

;; deleting : Rig Natural (Listof Header) -> Answer
(define (deleting g n headers) (send g 'DELETE (node-path n) headers))

;; moving : String Json -> (Rig Natural (Listof Header) -> Answer)     a POST of BODY to node N's WORD
(define (moving word body)
  (lambda (g n headers) (send g 'POST (s+ (node-path n) "/" word) (cons json-ct headers) (json body))))

;; made-then : Rig String String ... -> Natural
;; Node 1 made, of KIND, then each WORD posted to it in turn; its revision.
(define (made-then g kind . words)
  (make! g 1 kind)
  (let loop ((ws words) (r 1))
    (if (null? ws)
        r
        (begin ((posting (car ws)) g 1 (list key1 (if-match r))) (loop (cdr ws) (+ r 1))))))

;; again : (-> Answer) -> Answer     THUNK twice; the second answer
(define (again thunk) (thunk) (thunk))

;; add-keys! : Rig Natural Natural -> Void     keys FROM to TO of account A
(define (add-keys! g from to)
  (run-write (rig-store g)
             (lambda (tx)
               (let loop ((n from))
                 (when (<= n to)
                   (insert-key! tx (kid n) acct-a (s+ "key " (number->string n)) (key-hash (secret-of n)) 1200)
                   (loop (+ n 1)))))))

(define (login-text email password name)
  (json (list (cons "email" email) (cons "password" password) (cons "name" name))))
(define (login! g password)
  (send g 'POST "/v1/login" (list json-ct) (login-text "ada@example.com" password "laptop")))

;; op-named : String -> Operation
(define (op-named id)
  (or (find (lambda (o) (equal? (member-of (op-of o) "operationId") id)) (operations))
      (error 'op-named "no such operation" id)))

;; request-media : String -> Json     operation ID's application/json request body
(define (request-media id)
  (member-of (member-of (member-of (op-of (op-named id)) "requestBody") "content") "application/json"))

;; example-of : String String -> Json     operation ID's request body example NAME, as the document holds it
(define (example-of id name)
  (let ((v (member-of (member-of (member-of (request-media id) "examples") name) "value")))
    (when (eq? v 'absent) (error 'example-of "no such example" id name))
    v))

;; The guide's folder, which its move example names.
(define guide-folder "0193a5c0-9000-7000-8000-000000000002")

;; A Contact's props over 4,096 bytes once stored.
(define big-contact-props
  (list (cons "emails"
              (map (lambda (k) (cons (s+ "e" (number->string k))
                                     (list (cons "address" "ada@example.com") (cons "label" (make-string 1000 #\x)))))
                   '(1 2 3 4 5)))))

(define over-16k (make-string 17000 #\a))

;;; Every operation's 401 with no key, and its 500, 503 and 504

;; Base = (List String Symbol String (Listof Header) (U String #f))
;;   an operation, and a request of it, its headers but the key, that
;;   reaches the route's first job on a fresh rig
(define (base op method target headers body) (list op method target headers body))
(define (on-node word) (s+ (node-path 1) "/" word))

(define bases
  (list
   (base "logIn" 'POST "/v1/login" (list json-ct) (login-text "ada@example.com" "correct horse battery" "laptop"))
   (base "getAccount" 'GET "/v1/account" '() #f)
   (base "listKeys" 'GET "/v1/keys" '() #f)
   (base "revokeKey" 'POST (s+ "/v1/keys/" (key-text 1) "/revoke") '() #f)
   (base "regenerateKey" 'POST (s+ "/v1/keys/" (key-text 1) "/regenerate") '() #f)
   (base "putNode" 'PUT (node-path 1) (list json-ct if-none) (json (content "note")))
   (base "getNode" 'GET (node-path 1) '() #f)
   (base "deleteNode" 'DELETE (node-path 1) (list (if-match 1)) #f)
   (base "listNodes" 'GET "/v1/nodes" '() #f)
   (base "listRevisions" 'GET (on-node "revisions") '() #f)
   (base "getRevision" 'GET (on-node "revisions/1") '() #f)
   (base "restoreRevision" 'POST (on-node "revisions/1/restore") (list (if-match 1)) #f)
   (base "archiveNode" 'POST (on-node "archive") (list (if-match 1)) #f)
   (base "unarchiveNode" 'POST (on-node "unarchive") (list (if-match 1)) #f)
   (base "trashNode" 'POST (on-node "trash") (list (if-match 1)) #f)
   (base "untrashNode" 'POST (on-node "untrash") (list (if-match 1)) #f)
   (base "markTaskDone" 'POST (on-node "done") (list (if-match 1)) #f)
   (base "markTaskWontDo" 'POST (on-node "wontdo") (list (if-match 1)) #f)
   (base "reopenTask" 'POST (on-node "reopen") (list (if-match 1)) #f)
   (base "moveNode" 'POST (on-node "move") (list json-ct (if-match 1)) "{\"parent\":null}")
   (base "moveChildren" 'POST (on-node "move-children") (list json-ct (if-match 1)) "{\"parent\":null}")
   (base "listLinks" 'GET (on-node "links") '() #f)
   (base "putLink" 'PUT (link-path 1 "mentions" 2) '() #f)
   (base "deleteLink" 'DELETE (link-path 1 "mentions" 2) '() #f)
   (base "listTags" 'GET "/v1/tags" '() #f)
   (base "renameTag" 'POST "/v1/tags/rename" (list json-ct) "{\"from\":\"a\",\"to\":\"b\"}")
   (base "removeTag" 'POST "/v1/tags/remove" (list json-ct) "{\"tag\":\"a\"}")
   (base "normaliseTags" 'POST "/v1/tags/normalise" (list json-ct) "{\"tags\":[\"a\"]}")
   (base "searchNodes" 'GET "/v1/search?q=apples" '() #f)
   (base "listChanges" 'GET "/v1/changes" '() #f)
   (base "getLatestChange" 'GET "/v1/changes/latest" '() #f)
   (base "getRequest" 'GET (s+ "/v1/requests/" (rid 1)) '() #f)))

;; base-send : Rig Base (Listof Header) -> Answer     BASE's request, FIRST before its own headers
(define (base-send g b first)
  (send g (cadr b) (caddr b) (append first (cadddr b)) (car (cddddr b))))

;; server-rows : (Listof Case)
;; Each base's 401 with no key (not a login's: it takes none), and its
;; 500, 503 and 504, every job raising.
(define server-rows
  (apply append
         (map (lambda (b)
                (let* ((op (car b)) (login? (string=? op "logIn")) (key (if login? '() (list key1))))
                  (append
                   (if login? '() (list (list op "no key" (lambda (g) (base-send g b '())) 401)))
                   (map (lambda (f)
                          (list op (car f) (lambda (g) ((rig-fault! g) ((cadr f))) (base-send g b key)) (caddr f)))
                        (list (list "a job that fails" a-failure 500)
                              (list "the database unavailable" db-unavailable 503)
                              (list "the deadline passed" deadline 504))))))
              bases)))

;;; A write that names a revision and takes a request ID

;; command-rows : String Natural (Rig Natural (Listof Header) -> Answer) (Rig -> Natural)
;;                (Listof (List String (Rig -> Answer))) -> (Listof Case)
;; OP's rows: SEND, a write to node N with the headers given (the key's
;; among them), applied (DONE, its status), replayed, and refused; READY
;; makes node 1 so that SEND applies to it, and answers its revision;
;; WRONGS are its 409s but request_id_reused, each a label and a request.
(define (command-rows op done sender ready wrongs)
  (append
   (list (list op "applied" (lambda (g) (sender g 1 (list key1 (if-match (ready g))))) done)
         (list op "a replay: the same request again, with its ID"
               (lambda (g) (let ((r (ready g))) (again (lambda () (sender g 1 (list key1 (if-match r) (rid-h 1)))))))
               200)
         (list op "a weak If-Match, with a request ID: the echo"
               (lambda (g) (ready g) (sender g 1 (list key1 (cons "If-Match" "W/\"1\"") (rid-h 3))))
               400)
         (list op "no key, with a request ID: the echo"
               (lambda (g) (sender g 1 (list (if-match 1) (rid-h 3))))
               401)
         (list op "no such node, with a request ID" (lambda (g) (sender g 9 (list key1 (if-match 1) (rid-h 3)))) 404)
         (list op "the request ID on another change"
               (lambda (g) (let ((r (ready g)))
                             (put! g 8 (content "note") if-none (rid-h 1))
                             (sender g 1 (list key1 (if-match r) (rid-h 1)))))
               409)
         (list op "a stale revision" (lambda (g) (let ((r (ready g))) (sender g 1 (list key1 (if-match (+ r 7)))))) 412)
         (list op "a mark of another history, with a request ID"
               (lambda (g) (let ((r (ready g))) (sender g 1 (list key1 (if-match r) (other-mark-h g) (rid-h 3)))))
               412)
         (list op "no If-Match, with a request ID" (lambda (g) (ready g) (sender g 1 (list key1 (rid-h 3)))) 428))
   (map (lambda (w) (list op (car w) (cadr w) 409)) wrongs)))

;; wrong : String (Rig Natural (Listof Header) -> Answer) (Rig -> Natural) -> (List String (Rig -> Answer))
;; A 409: node 1 made by BUILD, which answers its revision, then SEND.
(define (wrong label sender build)
  (list label (lambda (g) (sender g 1 (list key1 (if-match (build g)))))))

(define (made-replaced g)
  (make! g 1 "note")
  (put! g 1 (replacing) (if-match 1))
  2)

(define (into-folder g)
  (make! g 2 "project")
  (make! g 1 "note")
  1)

(define move-to-2 (moving "move" (list (cons "parent" (nid-text 2)))))
(define move-out (moving "move-children" (list (cons "parent" 'null))))

;; Case = (List String String (Rig -> Answer) Natural)
;;   the operationId, what the case does, its request on a fresh rig, and
;;   the status it expects
(define answer-cases
  (append
   (list
    ;; health and the account
    (list "getHealth" "no key" (lambda (g) (send g 'GET "/health" '())) 200)
    (list "getAccount" "the key's account" (lambda (g) (get g "/v1/account")) 200)
    (list "getAccount" "a key no row holds" (lambda (g) (send g 'GET "/v1/account" (list (key-h 9)))) 401)
    (list "getAccount" "a key in the wrong shape"
          (lambda (g) (send g 'GET "/v1/account" (list (cons "Authorization" "Bearer nope")))) 401)

    ;; login
    (list "logIn" "the guide's" (lambda (g) (login! g "correct horse battery")) 201)
    (list "logIn" "not JSON" (lambda (g) (send g 'POST "/v1/login" (list json-ct) "{")) 400)
    (list "logIn" "a member more"
          (lambda (g) (send g 'POST "/v1/login" (list json-ct)
                            (json (list (cons "email" "ada@example.com") (cons "password" "x")
                                        (cons "name" "laptop") (cons "remember" #t)))))
          400)
    (list "logIn" "a wrong password" (lambda (g) (login! g "wrong")) 401)
    (list "logIn" "an email with no account"
          (lambda (g) (send g 'POST "/v1/login" (list json-ct) (login-text "nobody@example.com" "x" "laptop"))) 401)
    (list "logIn" "the right password, at 100 active keys"
          (lambda (g) (add-keys! g 2 100) (login! g "correct horse battery")) 409)
    (list "logIn" "a body over 16 KiB"
          (lambda (g) (send g 'POST "/v1/login" (list json-ct) (login-text "ada@example.com" over-16k "laptop"))) 413)
    (list "logIn" "no Content-Type"
          (lambda (g) (send g 'POST "/v1/login" '() (login-text "ada@example.com" "x" "laptop"))) 415)
    (list "logIn" "a sixth try in the window, after five wrong"
          (lambda (g) (for-each (lambda (i) (login! g "wrong")) '(1 2 3 4 5)) (login! g "correct horse battery")) 429)
    (list "logIn" "the hasher busy" (lambda (g) ((rig-busy! g) #t) (login! g "correct horse battery")) 503)

    ;; keys
    (list "listKeys" "a page of one, and its next" (lambda (g) (add-keys! g 2 2) (get g "/v1/keys?limit=1")) 200)
    (list "listKeys" "the last page" (lambda (g) (get g "/v1/keys")) 200)
    (list "listKeys" "a limit of 0" (lambda (g) (get g "/v1/keys?limit=0")) 400)
    (list "revokeKey" "another key of the account"
          (lambda (g) (add-keys! g 2 2) (send g 'POST (s+ "/v1/keys/" (key-text 2) "/revoke") (list key1))) 200)
    (list "revokeKey" "an id that is no UUID" (lambda (g) (send g 'POST "/v1/keys/nope/revoke" (list key1))) 400)
    (list "revokeKey" "no such key" (lambda (g) (send g 'POST (s+ "/v1/keys/" (key-text 9) "/revoke") (list key1))) 404)
    (list "regenerateKey" "the key itself"
          (lambda (g) (send g 'POST (s+ "/v1/keys/" (key-text 1) "/regenerate") (list key1))) 200)
    (list "regenerateKey" "an id that is no UUID" (lambda (g) (send g 'POST "/v1/keys/nope/regenerate" (list key1))) 400)
    (list "regenerateKey" "another key of the account"
          (lambda (g) (add-keys! g 2 2) (send g 'POST (s+ "/v1/keys/" (key-text 2) "/regenerate") (list key1))) 403)
    (list "regenerateKey" "no such key"
          (lambda (g) (send g 'POST (s+ "/v1/keys/" (key-text 9) "/regenerate") (list key1))) 404)

    ;; make and replace
    (list "putNode" "the guide's make" (lambda (g) (put! g 1 (example-of "putNode" "make") if-none)) 201)
    (list "putNode" "the guide's make with tags" (lambda (g) (put! g 1 (example-of "putNode" "makeTagged") if-none)) 201)
    (list "putNode" "a Note about a time" (lambda (g) (put! g 1 (example-of "putNode" "makeNoteAt") if-none)) 201)
    (list "putNode" "a finished Task" (lambda (g) (put! g 1 (example-of "putNode" "makeFinishedTask") if-none)) 201)
    (list "putNode" "a Contact" (lambda (g) (put! g 1 (example-of "putNode" "makeContact") if-none)) 201)
    (list "putNode" "a Project" (lambda (g) (make! g 1 "project")) 201)
    (list "putNode" "a Note in a Journal, with a request ID: the echo"
          (lambda (g) (make! g 2 "journal") (put! g 1 (content "note" (in 2)) if-none (rid-h 1))) 201)
    (list "putNode" "the guide's replace"
          (lambda (g) (make! g 1 "note") (put! g 1 (example-of "putNode" "replace") (if-match 1))) 200)
    (list "putNode" "a replay of a make"
          (lambda (g) (again (lambda () (put! g 1 (content "note") if-none (rid-h 1))))) 200)
    (list "putNode" "a replay of a replace"
          (lambda (g) (make! g 1 "note") (again (lambda () (put! g 1 (replacing) (if-match 1) (rid-h 1))))) 200)
    (list "putNode" "not JSON" (lambda (g) (send g 'PUT (node-path 1) (list key1 json-ct if-none) "{")) 400)
    (list "putNode" "a member more, with a request ID: the echo"
          (lambda (g) (put! g 1 (content "note" (cons "color" "red")) if-none (rid-h 1))) 400)
    (list "putNode" "a replace whose props only a Task takes: read first, so the mark"
          (lambda (g) (make! g 1 "note") (put! g 1 (replacing (props (cons "status" "DONE"))) (if-match 1))) 400)
    (list "putNode" "no key, with a request ID: the echo"
          (lambda (g) (send g 'PUT (node-path 1) (list json-ct if-none (rid-h 1)) (json (content "note")))) 401)
    (list "putNode" "a replace of no node, with a request ID: the echo"
          (lambda (g) (put! g 1 (replacing) (if-match 1) (rid-h 1))) 404)
    (list "putNode" "a replace naming another kind"
          (lambda (g) (make! g 1 "note") (put! g 1 (cons (cons "kind" "task") (replacing)) (if-match 1))) 409)
    (list "putNode" "a replace of a trashed node"
          (lambda (g) (put! g 1 (replacing) (if-match (made-then g "note" "trash")))) 409)
    (list "putNode" "a make under a Note" (lambda (g) (make! g 2 "note") (make! g 1 "note" (in 2))) 409)
    (list "putNode" "a replace that changes a Task's status"
          (lambda (g) (make! g 1 "task") (put! g 1 (replacing (props (cons "status" "DONE"))) (if-match 1))) 409)
    (list "putNode" "the request ID on another change"
          (lambda (g) (make! g 1 "note") (put! g 2 (content "note") if-none (rid-h 1))
                  (put! g 1 (replacing) (if-match 1) (rid-h 1)))
          409)
    (list "putNode" "a stale revision" (lambda (g) (make! g 1 "note") (put! g 1 (replacing) (if-match 5))) 412)
    (list "putNode" "a make on an id in use" (lambda (g) (make! g 1 "note") (make! g 1 "note")) 412)
    (list "putNode" "a mark of another history, with a request ID: the echo"
          (lambda (g) (make! g 1 "note") (put! g 1 (replacing) (if-match 1) (other-mark-h g) (rid-h 1))) 412)
    (list "putNode" "a body over 1 MiB"
          (lambda (g) (put! g 1 (list (cons "kind" "note") (cons "title" "") (cons "body" (make-string 1048577 #\a))
                                      (cons "content_type" "text/plain"))
                            if-none))
          413)
    (list "putNode" "props over 4,096 bytes, with a request ID: the echo"
          (lambda (g) (put! g 1 (content "contact" (cons "props" big-contact-props)) if-none (rid-h 1))) 413)
    (list "putNode" "no Content-Type, with a request ID: the echo"
          (lambda (g) (send g 'PUT (node-path 1) (list key1 if-none (rid-h 1)) (json (content "note")))) 415)
    (list "putNode" "neither precondition, with a request ID: the echo"
          (lambda (g) (send g 'PUT (node-path 1) (list key1 json-ct (rid-h 1)) (json (content "note")))) 428)

    ;; one node
    (list "getNode" "a Project" (lambda (g) (make! g 1 "project") (get g (node-path 1))) 200)
    (list "getNode" "a Journal" (lambda (g) (make! g 1 "journal") (get g (node-path 1))) 200)
    (list "getNode" "a Note about a time"
          (lambda (g) (put! g 1 (example-of "putNode" "makeNoteAt") if-none) (get g (node-path 1))) 200)
    (list "getNode" "a finished Task"
          (lambda (g) (put! g 1 (example-of "putNode" "makeFinishedTask") if-none) (get g (node-path 1))) 200)
    (list "getNode" "a Task, its status filled in" (lambda (g) (make! g 1 "task") (get g (node-path 1))) 200)
    (list "getNode" "a Contact"
          (lambda (g) (put! g 1 (example-of "putNode" "makeContact") if-none) (get g (node-path 1))) 200)
    (list "getNode" "If-None-Match on a read is ignored: no 304"
          (lambda (g) (make! g 1 "note") (get g (node-path 1) (cons "If-None-Match" "\"1\""))) 200)
    (list "getNode" "an id of version 4" (lambda (g) (get g "/v1/nodes/0190b3a4-5c6d-4e8f-9a0b-1c2d3e4f5a6b")) 400)
    (list "getNode" "no such node" (lambda (g) (get g (node-path 9))) 404)

    ;; lists
    (list "listNodes" "a page of one, and its next" (lambda (g) (make! g 1 "note") (make! g 2 "task") (get g "/v1/nodes?limit=1")) 200)
    (list "listNodes" "by state, parent and tag"
          (lambda (g) (make! g 1 "note" (cons "tags" (vector "Errands"))) (get g "/v1/nodes?state=active&parent=null&tag=errands"))
          200)
    (list "listNodes" "a state that is none" (lambda (g) (get g "/v1/nodes?state=purged")) 400)
    (list "listNodes" "a parent that is no node" (lambda (g) (get g (s+ "/v1/nodes?parent=" (nid-text 9)))) 404)

    ;; revisions
    (list "listRevisions" "a page of one, and its next"
          (lambda (g) (made-replaced g) (get g (s+ (node-path 1) "/revisions?limit=1"))) 200)
    (list "listRevisions" "a Task's" (lambda (g) (made-then g "task" "done") (get g (s+ (node-path 1) "/revisions"))) 200)
    (list "listRevisions" "after 0" (lambda (g) (get g (s+ (node-path 1) "/revisions?after=0"))) 400)
    (list "listRevisions" "no such node" (lambda (g) (get g (s+ (node-path 9) "/revisions"))) 404)
    (list "getRevision" "revision 1"
          (lambda (g) (make! g 1 "note" (cons "tags" (vector "errands"))) (get g (s+ (node-path 1) "/revisions/1"))) 200)
    (list "getRevision" "revision 0" (lambda (g) (get g (s+ (node-path 1) "/revisions/0"))) 400)
    (list "getRevision" "a revision with no copy"
          (lambda (g) (made-then g "note" "archive") (get g (s+ (node-path 1) "/revisions/2"))) 404)

    ;; folders: the bulk move
    (list "moveChildren" "to the top level"
          (lambda (g) (make! g 1 "project") (make! g 2 "note" (in 1)) (move-out g 1 (list key1 (if-match 1)))) 200)
    (list "moveChildren" "a body that is no object"
          (lambda (g) (send g 'POST (on-node "move-children") (list key1 json-ct (if-match 1)) "[]")) 400)
    (list "moveChildren" "a request ID, which it refuses"
          (lambda (g) (make! g 1 "project") (move-out g 1 (list key1 (if-match 1) (rid-h 1)))) 400)
    (list "moveChildren" "no such folder" (lambda (g) (move-out g 9 (list key1 (if-match 1)))) 404)
    (list "moveChildren" "to a Note"
          (lambda (g) (make! g 1 "project") (make! g 2 "note")
                  ((moving "move-children" (list (in 2))) g 1 (list key1 (if-match 1))))
          409)
    (list "moveChildren" "to a folder inside it"
          (lambda (g) (make! g 1 "project") (make! g 2 "project" (in 1))
                  ((moving "move-children" (list (in 2))) g 1 (list key1 (if-match 1))))
          409)
    (list "moveChildren" "a stale revision" (lambda (g) (make! g 1 "project") (move-out g 1 (list key1 (if-match 4)))) 412)
    (list "moveChildren" "a mark of another history"
          (lambda (g) (make! g 1 "project") (move-out g 1 (list key1 (if-match 1) (other-mark-h g)))) 412)
    (list "moveChildren" "a body over 16 KiB"
          (lambda (g) ((moving "move-children" (list (cons "parent" 'null) (cons "pad" over-16k))) g 1
                       (list key1 (if-match 1))))
          413)
    (list "moveChildren" "no Content-Type"
          (lambda (g) (send g 'POST (on-node "move-children") (list key1 (if-match 1)) "{\"parent\":null}")) 415)
    (list "moveChildren" "no If-Match" (lambda (g) (move-out g 1 (list key1))) 428)

    ;; folders: one move, past command-rows
    (list "moveNode" "not JSON" (lambda (g) (send g 'POST (on-node "move") (list key1 json-ct (if-match 1)) "{")) 400)
    (list "moveChildren" "not JSON"
          (lambda (g) (send g 'POST (on-node "move-children") (list key1 json-ct (if-match 1)) "{")) 400)
    (list "moveNode" "a body with no parent, with a request ID: the echo"
          (lambda (g) (send g 'POST (on-node "move") (list key1 json-ct (if-match 1) (rid-h 1)) "{}")) 400)
    (list "moveNode" "a body over 16 KiB, with a request ID: the echo"
          (lambda (g) ((moving "move" (list (cons "parent" 'null) (cons "pad" over-16k))) g 1
                       (list key1 (if-match 1) (rid-h 1))))
          413)
    (list "moveNode" "no Content-Type, with a request ID: the echo"
          (lambda (g) (send g 'POST (on-node "move") (list key1 (if-match 1) (rid-h 1)) "{\"parent\":null}")) 415)

    ;; links
    (list "listLinks" "out, each with the node at the other end"
          (lambda (g) (make! g 1 "note") (put! g 2 (example-of "putNode" "makeContact") if-none)
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1)) (get g (on-node "links")))
          200)
    (list "listLinks" "in, a page of one, and its next"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (make! g 3 "task")
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1)) (send g 'PUT (link-path 3 "blocks" 2) (list key1))
                  (get g (s+ (node-path 2) "/links?direction=in&limit=1")))
          200)
    (list "listLinks" "a direction that is none" (lambda (g) (get g (s+ (on-node "links") "?direction=up"))) 400)
    (list "listLinks" "no such node" (lambda (g) (get g (s+ (node-path 9) "/links"))) 404)
    (list "putLink" "made, with a request ID: the echo"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'PUT (link-path 1 "mentions" 2) (list key1 (rid-h 1))))
          201)
    (list "putLink" "already there"
          (lambda (g) (make! g 1 "note") (make! g 2 "note")
                  (again (lambda () (send g 'PUT (link-path 1 "related" 2) (list key1)))))
          200)
    (list "putLink" "a replay"
          (lambda (g) (make! g 1 "note") (make! g 2 "note")
                  (again (lambda () (send g 'PUT (link-path 1 "blocks" 2) (list key1 (rid-h 1))))))
          200)
    (list "putLink" "a node to itself" (lambda (g) (make! g 1 "note") (send g 'PUT (link-path 1 "mentions" 1) (list key1))) 400)
    (list "putLink" "If-Match, with a request ID: the echo"
          (lambda (g) (send g 'PUT (link-path 1 "mentions" 2) (list key1 (if-match 1) (rid-h 1)))) 400)
    (list "putLink" "no key, with a request ID: the echo"
          (lambda (g) (send g 'PUT (link-path 1 "mentions" 2) (list (rid-h 1)))) 401)
    (list "putLink" "a target that is no node, with a request ID: the echo"
          (lambda (g) (make! g 1 "note") (send g 'PUT (link-path 1 "mentions" 9) (list key1 (rid-h 1)))) 404)
    (list "putLink" "a target in the trash"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") ((posting "trash") g 2 (list key1 (if-match 1)))
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1)))
          409)
    (list "putLink" "the request ID on another change"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (put! g 8 (content "note") if-none (rid-h 1))
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1 (rid-h 1))))
          409)
    (list "putLink" "a mark of another history"
          (lambda (g) (make! g 1 "note") (make! g 2 "note")
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1 (other-mark-h g) (rid-h 1))))
          412)
    (list "deleteLink" "removed, with a request ID: the echo"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'PUT (link-path 1 "mentions" 2) (list key1))
                  (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (rid-h 1))))
          204)
    (list "deleteLink" "a replay"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'PUT (link-path 1 "mentions" 2) (list key1))
                  (again (lambda () (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (rid-h 1))))))
          200)
    (list "deleteLink" "If-Match, with a request ID: the echo"
          (lambda (g) (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (if-match 1) (rid-h 1)))) 400)
    (list "deleteLink" "no key, with a request ID: the echo"
          (lambda (g) (send g 'DELETE (link-path 1 "mentions" 2) (list (rid-h 1)))) 401)
    (list "deleteLink" "no such link"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (rid-h 1))))
          404)
    (list "deleteLink" "the request ID on another change"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'PUT (link-path 1 "mentions" 2) (list key1))
                  (put! g 8 (content "note") if-none (rid-h 1))
                  (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (rid-h 1))))
          409)
    (list "deleteLink" "a mark of another history"
          (lambda (g) (make! g 1 "note") (make! g 2 "note") (send g 'PUT (link-path 1 "mentions" 2) (list key1))
                  (send g 'DELETE (link-path 1 "mentions" 2) (list key1 (other-mark-h g) (rid-h 1))))
          412)

    ;; tags
    (list "listTags" "a page of one, and its next"
          (lambda (g) (make! g 1 "note" (cons "tags" (vector "errands" "home-life"))) (get g "/v1/tags?limit=1")) 200)
    (list "listTags" "a limit that is no number" (lambda (g) (get g "/v1/tags?limit=x")) 400)
    (list "normaliseTags" "the guide's"
          (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1 json-ct) (json (example-of "normaliseTags" "guide")))) 200)
    (list "normaliseTags" "a mark of another history and a request ID, ignored"
          (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1 json-ct (other-mark-h g) (rid-h 1) (if-match 1))
                            "{\"tags\":[]}"))
          200)
    (list "normaliseTags" "not JSON" (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1 json-ct) "{")) 400)
    (list "normaliseTags" "tags that are no list"
          (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1 json-ct) "{\"tags\":\"work\"}")) 400)
    (list "normaliseTags" "a body over 16 KiB"
          (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1 json-ct) (json (list (cons "tags" (vector over-16k)))))) 413)
    (list "normaliseTags" "no Content-Type" (lambda (g) (send g 'POST "/v1/tags/normalise" (list key1) "{\"tags\":[]}")) 415)

    ;; search
    (list "searchNodes" "the guide's"
          (lambda (g) (make! g 1 "note" (cons "body" "* apples\n* green pears"))
                  (get g "/v1/search?q=apples%20%22green%20pears%22"))
          200)
    (list "searchNodes" "no q" (lambda (g) (get g "/v1/search")) 400)
    (list "searchNodes" "a parent that is no node" (lambda (g) (get g (s+ "/v1/search?q=apples&parent=" (nid-text 9)))) 404)

    (list "deleteNode" "a trashed node, with a request ID: the echo"
          (lambda (g) (deleting g 1 (list key1 (if-match (made-then g "note" "trash")) (rid-h 1)))) 204)

    ;; changes
    (list "listChanges" "every change from the start: a link, an unlink, a purge"
          (lambda (g) (make! g 1 "note") (make! g 2 "note")
                  (send g 'PUT (link-path 1 "mentions" 2) (list key1 (rid-h 1)))
                  (send g 'DELETE (link-path 1 "mentions" 2) (list key1))
                  ((posting "trash") g 2 (list key1 (if-match 1)))
                  (deleting g 2 (list key1 (if-match 2)))
                  (get g "/v1/changes"))
          200)
    (list "listChanges" "from a cursor"
          (lambda (g) (make! g 1 "note")
                  (let ((cursor (member-of (answer-json (get g "/v1/changes/latest")) "cursor")))
                    (make! g 2 "task")
                    (get g (s+ "/v1/changes?limit=1&after=" cursor))))
          200)
    (list "listChanges" "an after that is no cursor" (lambda (g) (get g "/v1/changes?after=zz")) 400)
    (list "listChanges" "a cursor from before this release" (lambda (g) (get g (s+ "/v1/changes?after=" (make-string 48 #\0)))) 410)
    (list "getLatestChange" "no change yet" (lambda (g) (get g "/v1/changes/latest")) 200)
    (list "getLatestChange" "after a change" (lambda (g) (make! g 1 "note") (get g "/v1/changes/latest")) 200)

    ;; requests
    (list "getRequest" "a make's ID" (lambda (g) (put! g 1 (content "note") if-none (rid-h 1)) (get g (s+ "/v1/requests/" (rid 1)))) 200)
    (list "getRequest" "an ID in upper case" (lambda (g) (get g (s+ "/v1/requests/" (string-upcase (rid 1))))) 400)
    (list "getRequest" "an ID on no change" (lambda (g) (get g (s+ "/v1/requests/" (rid 2)))) 404))

   ;; a tag's rename and removal
   (apply append
          (map (lambda (t)
                 (let ((word (car t)) (op (cadr t)) (refused (caddr t)))
                   (define (post body . headers) (lambda (g) (send g 'POST (s+ "/v1/tags/" word) (append (list key1 json-ct) headers) body)))
                   (define guide (json (example-of op "guide")))
                   (list (list op "the guide's"
                               (lambda (g) (make! g 1 "note" (cons "tags" (vector "home-life" "errands"))) ((post guide) g))
                               200)
                         (list op "a tag no node carries" (post guide) 200)
                         (list op (car refused) (post (cadr refused)) 400)
                         (list op "not JSON" (post "{") 400)
                         (list op "If-Match" (post guide (if-match 1)) 400)
                         (list op "a request ID, which it refuses" (post guide (rid-h 1)) 400)
                         (list op "a mark of another history" (lambda (g) ((post guide (other-mark-h g)) g)) 412)
                         (list op "a body over 16 KiB" (post (json (list (cons "tag" over-16k)))) 413)
                         (list op "no Content-Type" (lambda (g) (send g 'POST (s+ "/v1/tags/" word) (list key1) guide)) 415))))
               (list (list "rename" "renameTag" (list "a from and a to that are one tag" "{\"from\":\"Work\",\"to\":\"work\"}"))
                     (list "remove" "removeTag" (list "a tag that is empty" "{\"tag\":\"\"}")))))

   ;; the commands that name a revision and take a request ID
   (command-rows "archiveNode" 200 (posting "archive") (lambda (g) (made-then g "note"))
                 (list (wrong "a trashed node" (posting "archive") (lambda (g) (made-then g "note" "trash")))))
   (command-rows "unarchiveNode" 200 (posting "unarchive") (lambda (g) (made-then g "note" "archive"))
                 (list (wrong "an active node" (posting "unarchive") (lambda (g) (made-then g "note")))))
   (command-rows "trashNode" 200 (posting "trash") (lambda (g) (made-then g "note" "archive"))
                 (list (wrong "a trashed node" (posting "trash") (lambda (g) (made-then g "note" "trash")))))
   (command-rows "untrashNode" 200 (posting "untrash") (lambda (g) (made-then g "note" "archive" "trash"))
                 (list (wrong "an active node" (posting "untrash") (lambda (g) (made-then g "note")))))
   (command-rows "deleteNode" 204 deleting (lambda (g) (made-then g "note" "trash"))
                 (list (wrong "an active node: wrong_state" deleting (lambda (g) (made-then g "note")))
                       (list "a trashed folder that holds a node: has_children"
                             (lambda (g) (make! g 1 "project") (make! g 2 "note" (in 1))
                                     ((posting "trash") g 1 (list key1 (if-match 1)))
                                     (deleting g 1 (list key1 (if-match 2)))))))
   (command-rows "markTaskDone" 200 (posting "done") (lambda (g) (made-then g "task" "wontdo"))
                 (list (wrong "a DONE Task: wrong_status" (posting "done") (lambda (g) (made-then g "task" "done")))
                       (wrong "a Note: not_a_task" (posting "done") (lambda (g) (made-then g "note")))
                       (wrong "a trashed Task: wrong_state" (posting "done") (lambda (g) (made-then g "task" "trash")))))
   (command-rows "markTaskWontDo" 200 (posting "wontdo") (lambda (g) (made-then g "task"))
                 (list (wrong "a WONTDO Task: wrong_status" (posting "wontdo") (lambda (g) (made-then g "task" "wontdo")))
                       (wrong "a Contact: not_a_task" (posting "wontdo") (lambda (g) (made-then g "contact")))
                       (wrong "a trashed Task: wrong_state" (posting "wontdo") (lambda (g) (made-then g "task" "trash")))))
   (command-rows "reopenTask" 200 (posting "reopen") (lambda (g) (made-then g "task" "done"))
                 (list (wrong "a TODO Task: wrong_status" (posting "reopen") (lambda (g) (made-then g "task")))
                       (wrong "a Project: not_a_task" (posting "reopen") (lambda (g) (made-then g "project")))
                       (wrong "a trashed DONE Task: wrong_state" (posting "reopen")
                              (lambda (g) (made-then g "task" "done" "trash")))))
   (command-rows "restoreRevision" 200 (posting "revisions/1/restore") made-replaced
                 (list (wrong "a trashed node" (posting "revisions/1/restore") (lambda (g) (made-then g "note" "trash")))))
   (command-rows "moveNode" 200 move-to-2 into-folder
                 (list (wrong "a trashed node: wrong_state" move-to-2
                              (lambda (g) (make! g 2 "project") (made-then g "note" "trash")))
                       (wrong "under a Note: invalid_parent" move-to-2
                              (lambda (g) (make! g 2 "note") (made-then g "note")))
                       (list "under its own child: would_loop"
                             (lambda (g) (make! g 1 "project") (make! g 2 "project" (in 1))
                                     (move-to-2 g 1 (list key1 (if-match 1)))))))
   server-rows))

;; headers-sent-to-be-ignored : (Listof (List String String String))
;; An operation, a header a case sends it that is no parameter of it, and
;; why: the case shows the app ignores the header. A header here that no
;; case sends fails the test after the cases.
(define headers-sent-to-be-ignored
  '(("GET /v1/nodes/{id}" "If-None-Match" "a read has no conditional form: the case shows no 304")
    ("POST /v1/tags/normalise" "Techo-Mark" "the route stores nothing: the case shows a wrong mark is no 412")
    ("POST /v1/tags/normalise" "Techo-Request-Id" "the route stores nothing: the case shows the ID is not echoed")
    ("POST /v1/tags/normalise" "If-Match" "the route names no node: the case shows it is not read")))

;; ignored-seen : (Listof (List String String))     the entries above that a case met
(define ignored-seen '())

;; case-request-problems : Rig -> (Listof String)
;; request-problems of each request the case sent, less the headers sent
;; to be ignored.
(define (case-request-problems g)
  (filter (lambda (e)
            (not (exists (lambda (x)
                           (let* ((tail (s+ ": header " (cadr x) " is sent, and is no parameter of " (car x)))
                                  (n (string-length e)) (k (string-length tail)))
                             (and (>= n k) (string=? (substring e (- n k) n) tail)
                                  (begin (unless (member (list (car x) (cadr x)) ignored-seen)
                                           (set! ignored-seen (cons (list (car x) (cadr x)) ignored-seen)))
                                         #t))))
                         headers-sent-to-be-ignored)))
          (apply append (map request-problems ((rig-sent g))))))

;; seen : (Listof (List String Natural (U String #f) (Listof String)))
;; What each case's answer was, as it came: its operation, its status,
;; its code (#f for none) and its headers' names, lower case.
(define seen '())

(let loop ((cases answer-cases) (k 1))
  (unless (null? cases)
    (let ((c (car cases)))
      (test-equal (s+ "answers: " (car c) " " (number->string (cadddr c)) ", " (cadr c))
        '()
        (attempt (lambda ()
                   (with-rig (s+ "case-" (number->string k) ".db")
                     (lambda (g)
                       (let* ((a ((caddr c) g))
                              (code (member-of (answer-json a) "code")))
                         (set! seen (cons (list (car c) (answer-status a) (and (string? code) code)
                                                (map car (answer-headers a)))
                                          seen))
                         (append (answer-problems (car c) (cadddr c) a)
                                 (case-request-problems g)))))))))
    (loop (cdr cases) (+ k 1))))

(test-equal "answers: every header listed as sent to be ignored was sent by a case"
  '()
  (attempt (lambda ()
             (filter (lambda (x) (not (member (list (car x) (cadr x)) ignored-seen)))
                     headers-sent-to-be-ignored))))

;;; ------------------------------------------------------------------
;;; Request bodies: the schema and the app judge alike

;; Sender = Rig String -> Answer     a body's text, sent where its route takes it

(define (create-sender g text) (send g 'PUT (node-path 1) (list key1 json-ct if-none) text))
(define (replace-sender g text) (make! g 1 "note") (send g 'PUT (node-path 1) (list key1 json-ct (if-match 1)) text))
(define (login-sender g text) (send g 'POST "/v1/login" (list json-ct) text))
(define (tag-sender word) (lambda (g text) (send g 'POST (s+ "/v1/tags/" word) (list key1 json-ct) text)))

;; folder-sender : String -> Sender
;; The guide's folder made, a Project 1 with a Note in it, then the body
;; to Project 1's WORD.
(define (folder-sender word)
  (lambda (g text)
    (send g 'PUT (s+ "/v1/nodes/" guide-folder) (list key1 json-ct if-none) (json (content "project")))
    (make! g 1 "project")
    (make! g 3 "note" (in 1))
    (send g 'POST (on-node word) (list key1 json-ct (if-match 1)) text)))

(define (obj* . kvs)
  (let loop ((kvs kvs) (acc '()))
    (if (null? kvs) (reverse acc) (loop (cddr kvs) (cons (cons (car kvs) (cadr kvs)) acc)))))

;; content-typed : String -> Json     a Note's make, its content_type T
(define (content-typed t) (obj* "kind" "note" "title" "A title" "body" "" "content_type" t))
;; email-keyed : String -> Json     a Contact's make, its one email under the id K
(define (email-keyed k) (content "contact" (props (cons "emails" (list (cons k (obj* "address" "a@example.com")))))))
;; country : String -> Json     a Contact's make, its one address in the country C
(define (country c) (content "contact" (props (cons "addresses" (obj* "a1" (obj* "countryCode" c))))))
;; note-at : String -> Json     a Note's make, about the time W
(define (note-at w) (content "note" (props (cons "at" w))))

;; BodyCase = (List String String Json Sender Symbol)
;;   the operationId, what the body is, the body, where it is sent, and
;;   'fits (the schema takes it, the app answers 2xx) or 'refused (the
;;   schema refuses it, the app answers 400)
(define body-cases
  (list
   (list "logIn" "the guide's" (example-of "logIn" "login") login-sender 'fits)
   (list "logIn" "no name" (obj* "email" "ada@example.com" "password" "x") login-sender 'refused)
   (list "logIn" "a member more" (obj* "email" "ada@example.com" "password" "x" "name" "l" "x" 1) login-sender 'refused)
   (list "logIn" "a name of 65 characters" (obj* "email" "ada@example.com" "password" "x" "name" (make-string 65 #\n))
         login-sender 'refused)
   (list "logIn" "a name that is a number" (obj* "email" "ada@example.com" "password" "x" "name" 7) login-sender 'refused)
   (list "putNode" "the guide's make" (example-of "putNode" "make") create-sender 'fits)
   (list "putNode" "the guide's make with tags" (example-of "putNode" "makeTagged") create-sender 'fits)
   (list "putNode" "a Note about a time" (example-of "putNode" "makeNoteAt") create-sender 'fits)
   (list "putNode" "the guide's finished Task" (example-of "putNode" "makeFinishedTask") create-sender 'fits)
   (list "putNode" "the guide's Contact" (example-of "putNode" "makeContact") create-sender 'fits)
   (list "putNode" "a Contact whose email names its @type"
         (content "contact" (props (cons "emails" (obj* "e1" (obj* "@type" "EmailAddress" "address" "a@example.com")))))
         create-sender 'fits)
   (list "putNode" "the guide's replace" (example-of "putNode" "replace") replace-sender 'fits)
   (list "putNode" "the restore mark's replace, from the guide"
         (obj* "title" "Shopping" "body" "milk" "content_type" "text/org") replace-sender 'fits)
   (list "putNode" "a replace with no content_type"
         (obj* "title" "Shopping" "body" "milk") replace-sender 'refused)
   (list "putNode" "a member more" (content "note" (cons "color" "red")) create-sender 'refused)
   (list "putNode" "a title that is a number" (append (list (cons "title" 7)) (cdr (content "note"))) create-sender 'refused)
   (list "putNode" "a kind that is none" (content "widget") create-sender 'refused)
   (list "putNode" "a title over 1,000 characters"
         (obj* "kind" "note" "title" (make-string 1001 #\t) "body" "" "content_type" "text/plain") create-sender 'refused)
   (list "putNode" "a Note's props with a member more" (content "note" (props (cons "due" "2026-12-01"))) create-sender 'refused)
   (list "putNode" "a Task's status that is none" (content "task" (props (cons "status" "LATER"))) create-sender 'refused)
   (list "putNode" "a Project with props" (content "project" (props (cons "at" "2026-12-01"))) create-sender 'refused)
   (list "putNode" "tags that are no list" (content "note" (cons "tags" "work")) create-sender 'refused)
   (list "putNode" "51 tags" (content "note" (cons "tags" (make-vector 51 "work"))) create-sender 'refused)
   (list "putNode" "a Contact with an empty map" (content "contact" (props (cons "emails" '()))) create-sender 'refused)
   (list "putNode" "a Contact member Techo does not hold" (content "contact" (props (cons "nicknames" (obj* "n1" (obj* "name" "Ada")))))
         create-sender 'refused)
   (list "putNode" "a Contact's map keyed by an id over 255 characters"
         (content "contact" (props (cons "emails" (list (cons (make-string 256 #\e) (obj* "address" "a@example.com"))))))
         create-sender 'refused)
   (list "putNode" "a Contact's email with no address" (content "contact" (props (cons "emails" (obj* "e1" (obj* "pref" 1)))))
         create-sender 'refused)
   (list "putNode" "a Contact's pref of 101"
         (content "contact" (props (cons "emails" (obj* "e1" (obj* "address" "a@example.com" "pref" 101)))))
         create-sender 'refused)
   (list "putNode" "a Contact's set with a word it does not take"
         (content "contact" (props (cons "emails" (obj* "e1" (obj* "address" "a@example.com" "contexts" (obj* "home" #t))))))
         create-sender 'refused)
   (list "putNode" "an organization with neither name nor units"
         (content "contact" (props (cons "organizations" (obj* "o1" (obj* "contexts" (obj* "work" #t))))))
         create-sender 'refused)
   (list "putNode" "a replace with an id" (cons (cons "id" (nid-text 1)) (replacing)) replace-sender 'refused)
   (list "putNode" "a replace with a parent" (replacing (cons "parent" 'null)) replace-sender 'refused)
   (list "moveNode" "the guide's: into a folder" (example-of "moveNode" "intoFolder") (folder-sender "move") 'fits)
   (list "moveNode" "to the top level" (example-of "moveNode" "toTop") (folder-sender "move") 'fits)
   (list "moveNode" "no member" '() (folder-sender "move") 'refused)
   (list "moveNode" "a parent that is a number" (obj* "parent" 7) (folder-sender "move") 'refused)
   (list "moveNode" "a member more" (obj* "parent" 'null "x" 1) (folder-sender "move") 'refused)
   (list "moveChildren" "to the top level" (example-of "moveChildren" "toTop") (folder-sender "move-children") 'fits)
   (list "moveChildren" "no member" '() (folder-sender "move-children") 'refused)
   (list "moveChildren" "a parent that is false" (obj* "parent" #f) (folder-sender "move-children") 'refused)
   (list "renameTag" "the guide's" (example-of "renameTag" "guide") (tag-sender "rename") 'fits)
   (list "renameTag" "no to" (obj* "from" "a") (tag-sender "rename") 'refused)
   (list "renameTag" "a member more" (obj* "from" "a" "to" "b" "x" 1) (tag-sender "rename") 'refused)
   (list "renameTag" "a from that is a number" (obj* "from" 1 "to" "b") (tag-sender "rename") 'refused)
   (list "renameTag" "a tag over 256 characters" (obj* "from" (make-string 257 #\a) "to" "b") (tag-sender "rename") 'refused)
   (list "removeTag" "the guide's" (example-of "removeTag" "guide") (tag-sender "remove") 'fits)
   (list "removeTag" "tags, not tag" (obj* "tags" "x") (tag-sender "remove") 'refused)
   (list "removeTag" "a tag that is a number" (obj* "tag" 5) (tag-sender "remove") 'refused)
   (list "normaliseTags" "the guide's" (example-of "normaliseTags" "guide") (tag-sender "normalise") 'fits)
   (list "normaliseTags" "a word over 256 characters, answered null" (obj* "tags" (vector (make-string 300 #\a)))
         (tag-sender "normalise") 'fits)
   (list "normaliseTags" "tags that is a string" (obj* "tags" "work") (tag-sender "normalise") 'refused)
   (list "normaliseTags" "a word that is a number" (obj* "tags" (vector 1)) (tag-sender "normalise") 'refused)
   (list "normaliseTags" "51 words" (obj* "tags" (make-vector 51 "a")) (tag-sender "normalise") 'refused)
   (list "normaliseTags" "words, not tags" (obj* "words" (vector)) (tag-sender "normalise") 'refused)
   ;; Each pattern a request body has, at its edges: the widest the app
   ;; takes, and just outside. A pattern narrower than the app fails a
   ;; "fits" row here; one wider fails a "refused" one.
   (list "putNode" "a content_type of capitals, digits, a space and ~" (content-typed "Text/X-Org; charset=UTF-8 ~!09") create-sender 'fits)
   (list "putNode" "a content_type that is / alone" (content-typed "/") create-sender 'fits)
   (list "putNode" "a content_type with a tab" (content-typed "text/org;\tq=1") create-sender 'refused)
   (list "putNode" "a content_type with no /" (content-typed "textorg") create-sender 'refused)
   (list "putNode" "a content_type with a letter outside ASCII" (content-typed "t\xE9;xt/org") create-sender 'refused)
   (list "putNode" "a Contact's map keyed by capitals, digits, - and _" (email-keyed "Aa0_-") create-sender 'fits)
   (list "putNode" "a Contact's map keyed by an id with a space" (email-keyed "a b") create-sender 'refused)
   (list "putNode" "a Contact's map keyed by an id with a dot" (email-keyed "a.b") create-sender 'refused)
   (list "putNode" "a countryCode of two capitals" (country "ZA") create-sender 'fits)
   (list "putNode" "a countryCode in small letters" (country "za") create-sender 'refused)
   (list "putNode" "a countryCode with a digit" (country "Z1") create-sender 'refused)
   (list "putNode" "a Note at a date" (note-at "2026-12-01") create-sender 'fits)
   (list "putNode" "a Note at a local time" (note-at "2026-12-01T15:00") create-sender 'fits)
   (list "putNode" "a Note at a moment" (note-at "2026-12-01T20:00:00Z") create-sender 'fits)
   (list "putNode" "a Note at seconds with no Z" (note-at "2026-12-01T20:00:00") create-sender 'refused)
   (list "putNode" "a Note at an hour with no minutes" (note-at "2026-12-01T20") create-sender 'refused)
   (list "putNode" "a Note at a time after a space" (note-at "2026-12-01 15:00") create-sender 'refused)
   (list "putNode" "a Note at a day of one digit" (note-at "2026-12-1") create-sender 'refused)
   (list "moveNode" "a parent's id in capitals" (obj* "parent" (string-upcase guide-folder)) (folder-sender "move") 'fits)
   (list "moveNode" "a parent's id of version 4" (obj* "parent" "0193a5c0-9000-4000-8000-000000000002")
         (folder-sender "move") 'refused)
   (list "moveNode" "a parent's id with a variant of c" (obj* "parent" "0193a5c0-9000-7000-c000-000000000002")
         (folder-sender "move") 'refused)))

(let loop ((cases body-cases) (k 1))
  (unless (null? cases)
    (let* ((c (car cases)) (fits? (eq? (list-ref c 4) 'fits)))
      (test-equal (s+ "bodies: " (car c) ", " (cadr c) (if fits? ": the schema takes it, and the app" ": the schema refuses it, and the app"))
        (if fits? '(#t taken) '(#f 400))
        (attempt (lambda ()
                   (let ((errs (schema-errors openapi-document (member-of (request-media (car c)) "schema") (caddr c))))
                     (with-rig (s+ "body-" (number->string k) ".db")
                       (lambda (g)
                         (let ((a ((cadddr c) g (json (caddr c)))))
                           (list (null? errs) (if (<= 200 (answer-status a) 299) 'taken (answer-status a)))))))))))
    (loop (cdr cases) (+ k 1))))

;;; ------------------------------------------------------------------
;;; Query parameters: what the description offers, the app takes

;; percent-encode : String -> String     each byte of its UTF-8 but A-Z a-z 0-9 - . _ ~ as %XX
(define (percent-encode s)
  (apply s+
         (map (lambda (b)
                (if (or (<= 65 b 90) (<= 97 b 122) (<= 48 b 57) (memv b '(45 46 95 126)))
                    (string (integer->char b))
                    (let ((h (string-upcase (number->string b 16))))
                      (s+ "%" (if (= (string-length h) 1) "0" "") h))))
              (bytevector->u8-list (string->utf8 s)))))

;; value-text : Json -> String
(define (value-text v) (if (string? v) v (number->string v)))

;; query-pairs : String Json -> String     NAME=V, or NAME=each&NAME=... for an array
(define (query-pairs name v)
  (if (vector? v)
      (let loop ((vs (vector->list v)) (out ""))
        (if (null? vs) out
            (loop (cdr vs) (s+ out (if (string=? out "") "" "&") name "=" (percent-encode (value-text (car vs)))))))
      (s+ name "=" (percent-encode (value-text v)))))

;; params-of : Operation -> (Listof Json)     its parameters, each deref'd
(define (params-of o)
  (let ((ps (member-of (op-of o) "parameters")))
    (if (vector? ps) (map deref (vector->list ps)) '())))

;; example-path : Operation -> String     its path, each parameter its example
(define (example-path o)
  (fold-left (lambda (path p)
               (if (equal? (member-of p "in") "path")
                   (let* ((name (s+ "{" (member-of p "name") "}"))
                          (i (let find-at ((i 0))
                               (cond ((> (+ i (string-length name)) (string-length path)) #f)
                                     ((string=? (substring path i (+ i (string-length name))) name) i)
                                     (else (find-at (+ i 1)))))))
                     (if i
                         (s+ (substring path 0 i) (value-text (member-of p "example"))
                             (substring path (+ i (string-length name)) (string-length path)))
                         path))
                   path))
             (cadr o) (params-of o)))

;; offered-values : Json -> (Listof Json)     a parameter's example, default and enum values
(define (offered-values p)
  (let ((schema (deref (member-of p "schema"))))
    (append (list (member-of p "example"))
            (let ((d (member-of schema "default"))) (if (eq? d 'absent) '() (list d)))
            (let ((e (member-of schema "enum"))) (if (vector? e) (vector->list e) '())))))

;; required-query : Operation Json -> String     the query's other required parameters, as their examples
(define (required-query o but)
  (apply s+
         (map (lambda (p) (s+ "&" (query-pairs (member-of p "name") (member-of p "example"))))
              (filter (lambda (p) (and (equal? (member-of p "in") "query") (eq? (member-of p "required") #t)
                                       (not (eq? p but))))
                      (params-of o)))))

;; ParamCase = (List String String String Json)     operation, label, target, a value
(define param-cases
  (apply append
         (map (lambda (o)
                (apply append
                       (map (lambda (p)
                              (map (lambda (v)
                                     (list (member-of (op-of o) "operationId")
                                           (s+ (member-of p "name") "=" (call-with-string-output-port (lambda (port) (write v port))))
                                           (s+ (example-path o) "?" (query-pairs (member-of p "name") v) (required-query o p))))
                                   (offered-values p)))
                            (filter (lambda (p) (equal? (member-of p "in") "query")) (params-of o)))))
              (filter (lambda (o) (string=? (car o) "get")) (operations)))))

;; The answers to them, on one rig: reads only.
(define param-answers
  (attempt (lambda ()
             (with-rig "params.db"
               (lambda (g)
                 (make! g 1 "note")
                 (in-order (lambda (c) (answer-status (get g (caddr c)))) param-cases))))))

(test-equal "params: there are query parameters to offer" #t (> (length param-cases) 20))

(let loop ((cases param-cases) (k 0))
  (unless (null? cases)
    (let ((c (car cases)))
      (test-equal (s+ "params: " (car c) " takes " (cadr c) ", as the description offers it")
        'taken
        (let ((status (if (list? param-answers) (list-ref param-answers k) param-answers)))
          (if (and (number? status) (not (= status 400))) 'taken status))))
    (loop (cdr cases) (+ k 1))))

;; pref-of : String -> Json     the parameter components/parameters names NAME
(define (pref-of name) (resolve-ref openapi-document (s+ "#/components/parameters/" name)))

;; RefusedParam = (List String String String (Pair String Json))
;;   operation, what, the query, the value the schema is asked of
(define refused-params
  (list (list "listNodes" "limit 0" "/v1/nodes?limit=0" '("Limit" . 0))
        (list "listNodes" "the state purged" "/v1/nodes?state=purged" '("State" . "purged"))
        (list "listNodes" "11 tags" (s+ "/v1/nodes?" (query-pairs "tag" (make-vector 11 "a")))
              (cons "TagFilter" (make-vector 11 "a")))
        (list "listLinks" "the direction up" (s+ (node-path 1) "/links?direction=up") '("Direction" . "up"))
        (list "searchNodes" "the kind Note" "/v1/search?q=a&kind=Note" '("SearchKind" . "Note"))
        (list "searchNodes" "q over 256 characters" (s+ "/v1/search?q=" (make-string 257 #\a))
              (cons "SearchQ" (make-string 257 #\a)))
        ;; the cursor is opaque text up to 255 characters (the review's B1):
        ;; the description refuses only one longer, and so does the app
        (list "listChanges" "an after of 256 characters" (s+ "/v1/changes?after=" (make-string 256 #\0))
              (cons "ChangesAfter" (make-string 256 #\0)))
        (list "listRevisions" "after 0" (s+ (node-path 1) "/revisions?after=0") '("RevisionsAfter" . 0))))

(for-each
 (lambda (c)
   (test-equal (s+ "params: " (car c) " refuses " (cadr c) ", as the description does")
     '(#f 400)
     (attempt (lambda ()
                (let* ((p (deref (pref-of (car (cadddr c)))))
                       (errs (schema-errors openapi-document (member-of p "schema") (cdr (cadddr c)))))
                  (with-rig "refused-param.db"
                    (lambda (g) (make! g 1 "note") (list (null? errs) (answer-status (get g (caddr c)))))))))))
 refused-params)

;;; Parameters at their patterns' edges

;; EdgeParam = (List String String Json (Rig -> Answer) Boolean Natural)
;;   what, the parameter's name in components, the value the schema is
;;   asked of, the request that carries it, whether the schema takes the
;;   value, and the status the app answers. The schema taking a value the
;;   app answers 400 is a description wider than the app, allowed and said
;;   in the row; the schema refusing one the app takes is never allowed.
(define up string-upcase)
(define v4-node "0190b3a4-5c6d-4e8f-9a0b-000000000001")
(define key-ab "abababab-abab-abab-abab-abababababab")
(define (ready g) (make! g 1 "note") (make! g 2 "note") (add-keys! g #xAB #xAB))
(define (with-if-match v) (lambda (g) (send g 'DELETE (node-path 1) (list key1 (cons "If-Match" v)))))
(define (with-request-id v)
  (lambda (g) (send g 'DELETE (node-path 1) (list key1 (if-match 1) (cons "Techo-Request-Id" v)))))
(define (with-mark v) (lambda (g) (send g 'DELETE (node-path 1) (list key1 (if-match 1) (cons "Techo-Mark" v)))))
(define (asking target) (lambda (g) (get g target)))

(define edge-params
  (list
   (list "a node's id in capitals" "NodeId" (up (nid-text 1)) (asking (s+ "/v1/nodes/" (up (nid-text 1)))) #t 200)
   (list "a node's id of version 4" "NodeId" v4-node (asking (s+ "/v1/nodes/" v4-node)) #f 400)
   (list "a node's id a digit short" "NodeId" "0190b3a4-5c6d-7e8f-9a0b-00000000001"
         (asking "/v1/nodes/0190b3a4-5c6d-7e8f-9a0b-00000000001") #f 400)
   (list "a key's id of no version, in capitals" "KeyId" (up key-ab)
         (lambda (g) (send g 'POST (s+ "/v1/keys/" (up key-ab) "/revoke") (list key1))) #t 200)
   (list "a key's id a digit short" "KeyId" "abababab-abab-abab-abab-abababababa"
         (lambda (g) (send g 'POST "/v1/keys/abababab-abab-abab-abab-abababababa/revoke" (list key1))) #f 400)
   (list "a key's id with a g" "KeyId" "gbababab-abab-abab-abab-abababababab"
         (lambda (g) (send g 'POST "/v1/keys/gbababab-abab-abab-abab-abababababab/revoke" (list key1))) #f 400)
   (list "a request ID in the path, lower case" "RequestIdPath" (rid 1) (asking (s+ "/v1/requests/" (rid 1))) #t 404)
   (list "a request ID in the path, in capitals" "RequestIdPath" (up (rid 12)) (asking (s+ "/v1/requests/" (up (rid 12)))) #f 400)
   (list "a link's target in capitals" "LinkTarget" (up (nid-text 2))
         (lambda (g) (send g 'PUT (s+ (node-path 1) "/links/mentions/" (up (nid-text 2))) (list key1))) #t 201)
   (list "a link's target of version 4" "LinkTarget" v4-node
         (lambda (g) (send g 'PUT (s+ (node-path 1) "/links/mentions/" v4-node) (list key1))) #f 400)
   (list "keys after an id of no version, in capitals" "KeysAfter" (up key-ab) (asking (s+ "/v1/keys?after=" (up key-ab))) #t 200)
   (list "keys after a word" "KeysAfter" "nope" (asking "/v1/keys?after=nope") #f 400)
   (list "nodes after an id in capitals" "NodesAfter" (up (nid-text 1)) (asking (s+ "/v1/nodes?after=" (up (nid-text 1)))) #t 200)
   (list "nodes after an id of version 4" "NodesAfter" v4-node (asking (s+ "/v1/nodes?after=" v4-node)) #f 400)
   (list "links after a type and an id in capitals" "LinksAfter" (s+ "blocks:" (up (nid-text 2)))
         (asking (s+ (node-path 1) "/links?after=blocks%3A" (up (nid-text 2)))) #t 200)
   (list "links after a type Techo has not" "LinksAfter" (s+ "likes:" (nid-text 2))
         (asking (s+ (node-path 1) "/links?after=likes%3A" (nid-text 2))) #f 400)
   (list "links after a type in capitals" "LinksAfter" (s+ "MENTIONS:" (nid-text 2))
         (asking (s+ (node-path 1) "/links?after=MENTIONS%3A" (nid-text 2))) #f 400)
   (list "links after an id alone" "LinksAfter" (nid-text 2) (asking (s+ (node-path 1) "/links?after=" (nid-text 2))) #f 400)
   (list "the children of an id in capitals" "Parent" (up (nid-text 1)) (asking (s+ "/v1/nodes?parent=" (up (nid-text 1)))) #t 200)
   (list "the children of NULL" "Parent" "NULL" (asking "/v1/nodes?parent=NULL") #f 400)
   (list "the children of an id of version 4" "Parent" v4-node (asking (s+ "/v1/nodes?parent=" v4-node)) #f 400)
   (list "If-Match of 16 digits within 2^53" "IfMatch" "\"9007199254740992\"" (with-if-match "\"9007199254740992\"") #t 412)
   (list "If-Match of 16 digits past 2^53: the schema is wider" "IfMatch" "\"9999999999999999\""
         (with-if-match "\"9999999999999999\"") #t 400)
   (list "If-Match of 17 digits" "IfMatch" "\"10000000000000000\"" (with-if-match "\"10000000000000000\"") #f 400)
   (list "If-Match of 0" "IfMatch" "\"0\"" (with-if-match "\"0\"") #f 400)
   (list "If-Match with a leading zero" "IfMatch" "\"01\"" (with-if-match "\"01\"") #f 400)
   (list "If-Match with no quotes" "IfMatch" "1" (with-if-match "1") #f 400)
   (list "If-Match, weak" "IfMatch" "W/\"1\"" (with-if-match "W/\"1\"") #f 400)
   (list "If-Match of a star" "IfMatch" "*" (with-if-match "*") #f 400)
   (list "a request ID of no version" "RequestId" key-ab (with-request-id key-ab) #t 409)
   (list "a request ID in capitals" "RequestId" (up (rid 12)) (with-request-id (up (rid 12))) #f 400)
   (list "a request ID a digit short" "RequestId" "abababab-abab-abab-abab-abababababa"
         (with-request-id "abababab-abab-abab-abab-abababababa") #f 400)
   (list "a mark of the highest first digit" "Mark" "7fffffffffffffff" (with-mark "7fffffffffffffff") #t 412)
   (list "a mark of zeros: the schema is wider" "Mark" "0000000000000000" (with-mark "0000000000000000") #t 400)
   (list "a mark whose first digit is 8" "Mark" "8000000000000000" (with-mark "8000000000000000") #f 400)
   (list "a mark in capitals" "Mark" "7FFFFFFFFFFFFFFF" (with-mark "7FFFFFFFFFFFFFFF") #f 400)
   (list "a mark a digit short" "Mark" "7ffffffffffffff" (with-mark "7ffffffffffffff") #f 400)))

(let loop ((cases edge-params) (k 1))
  (unless (null? cases)
    (let ((c (car cases)))
      (test-equal (s+ "params: " (car c) ": the schema " (if (list-ref c 4) "takes" "refuses") " it, and the app answers "
                      (number->string (list-ref c 5)))
        (list (list-ref c 4) (list-ref c 5))
        (attempt (lambda ()
                   (let ((errs (schema-errors openapi-document (member-of (deref (pref-of (cadr c))) "schema") (caddr c))))
                     (with-rig (s+ "edge-" (number->string k) ".db")
                       (lambda (g) (ready g) (list (null? errs) (answer-status ((cadddr c) g))))))))))
    (loop (cdr cases) (+ k 1))))

;;; ------------------------------------------------------------------
;;; Coverage of the answers

;; statuses-not-exercised : (Listof (List String Natural String))
;; An operation's status no case makes, with the reason. Empty: every
;; status listed so far is made by a case.
(define statuses-not-exercised '())

(test-equal "coverage: every status an operation lists is a case's, or excused with a reason"
  '()
  (attempt (lambda ()
             (let* ((listed (apply append
                                   (map (lambda (o)
                                          (map (lambda (r) (cons (member-of (op-of o) "operationId")
                                                                 (or (string->number (car r)) (car r))))
                                               (responses-of o)))
                                        (operations))))
                    (exercised (map (lambda (c) (cons (car c) (cadddr c))) answer-cases))
                    (excused (map (lambda (x) (cons (car x) (cadr x))) statuses-not-exercised)))
               (append
                (map (lambda (p) (list 'not-exercised p))
                     (filter (lambda (p) (not (or (member p exercised) (member p excused)))) listed))
                (map (lambda (p) (list 'excused-and-exercised p))
                     (filter (lambda (p) (member p exercised)) excused))
                (map (lambda (p) (list 'excused-and-not-listed p))
                     (filter (lambda (p) (not (member p listed))) excused))
                (map (lambda (x) (list 'excused-with-no-reason x))
                     (filter (lambda (x) (not (and (string? (caddr x)) (> (string-length (caddr x)) 0))))
                             statuses-not-exercised)))))))

;; responses-of-op : Operation -> (Listof (List String Natural Json))     id, status, response
(define (op-responses o)
  (map (lambda (r) (list (member-of (op-of o) "operationId") (string->number (car r)) (cdr r))) (responses-of o)))

;; seen-of : String Natural -> (Listof (List String Natural (U String #f) (Listof String)))
(define (seen-of id status)
  (filter (lambda (x) (and (string=? (car x) id) (eqv? (cadr x) status))) seen))

(test-equal "coverage: every code a response lists is answered by one of its cases"
  '()
  (attempt (lambda ()
             (apply append
                    (map (lambda (o)
                           (apply append
                                  (map (lambda (r)
                                         (let ((content (member-of (caddr r) "content")))
                                           (map (lambda (code) (list (car r) (cadr r) code))
                                                (filter (lambda (code)
                                                          (not (exists (lambda (x) (equal? (caddr x) code))
                                                                       (seen-of (car r) (cadr r)))))
                                                        (if (json-object? content)
                                                            (apply append
                                                                   (map (lambda (m) (codes-in-schema (member-of (cdr m) "schema") '()))
                                                                        content))
                                                            '())))))
                                       (op-responses o))))
                         (operations))))))

(test-equal "coverage: every header a response describes is sent by one of its cases"
  '()
  (attempt (lambda ()
             (apply append
                    (map (lambda (o)
                           (apply append
                                  (map (lambda (r)
                                         (let ((hs (member-of (caddr r) "headers")))
                                           (map (lambda (h) (list (car r) (cadr r) h))
                                                (filter (lambda (h)
                                                          (not (exists (lambda (x) (member (string-downcase h) (cadddr x)))
                                                                       (seen-of (car r) (cadr r)))))
                                                        (if (json-object? hs) (map car hs) '())))))
                                       (op-responses o))))
                         (operations))))))

(test-end "openapi")

(exit (suite-exit-status runner))
