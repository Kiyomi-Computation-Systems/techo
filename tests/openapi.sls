#!r6rs
;;; (openapi): the API's OpenAPI 3.1.0 description, docs/openapi.yaml's
;;; data (slice 13). One JSON value, as (jsonparse easy) holds JSON: an
;;; object an alist with string keys, in the order the file prints them;
;;; an array a vector; the symbol null. scripts/openapi.sps prints it with
;;; (openapi-yaml), and `make openapi` writes the file;
;;; tests/test-openapi.sps holds it to the build. Test-only: it lives in
;;; tests/. Pure.
;;;
;;; The guide, docs/api.md, is the contract. Where the two differ, the
;;; guide wins and this has a bug. Each operation links its section of
;;; the guide for what a schema cannot say.
;;;
;;; How it is laid out, for the one who adds a route:
;;;   - an operation: operationId, summary, description, tags (declared in
;;;     `tags`), security when it is not the key's, externalDocs (guide's
;;;     anchor), parameters, requestBody, responses.
;;;   - a request is described as the server judges it: where it refuses an
;;;     unknown member, additionalProperties is false (the ...Input schemas
;;;     and the bodies). An answer is left open (no additionalProperties),
;;;     as the guide says an item may gain members, but lists every member
;;;     sent today, `required` exactly for those always there.
;;;   - each response's content has a schema and one example; a request
;;;     body's, named examples.
;;;   - an error is application/problem+json: `problem`'s schema, the
;;;     Problem schema with the status and the codes this response can
;;;     carry, and the first code's body as its example (`codes` below
;;;     writes (techo errors)' table out). A response used by more than
;;;     one operation is under components/responses.
;;;   - a header always on a response is `required: true`. A header on
;;;     some of a status's answers (an ETag a replay lacks, the request
;;;     ID's echo) is described and not required.
;;;   - a route that takes Techo-Request-Id can answer a replay: its 200 is
;;;     `replayable`'s, its own answer or the feed's item.
(library (openapi)
  (export openapi-document openapi-routes)
  (import (rnrs)
          (only (techo version) techo-version))

  ;;; Helpers

  (define guide-url "https://github.com/Kiyomi-Computation-Systems/techo/blob/main/docs/api.md")

  (define (s+ . xs) (apply string-append xs))

  ;; obj : String Json ... -> Json     an object of KEY VALUE pairs, in order
  (define (obj . kvs)
    (let loop ((kvs kvs) (acc '()))
      (cond ((null? kvs) (reverse acc))
            ((or (null? (cdr kvs)) (not (string? (car kvs))))
             (assertion-violation 'obj "keys and values in pairs, each key a string" kvs))
            (else (loop (cddr kvs) (cons (cons (car kvs) (cadr kvs)) acc))))))

  ;; arr : Json ... -> Json     an array
  (define (arr . xs) (list->vector xs))

  ;; strings : (Listof String) -> Json     an array of strings
  (define (strings xs) (list->vector xs))

  ;; text : String ... -> String     each a line, ending in a newline
  (define (text . lines) (apply string-append (map (lambda (l) (s+ l "\n")) lines)))

  ;; words : (Listof String) -> String     "`a`, `b` or `c`"
  (define (words ws)
    (let loop ((ws ws) (out ""))
      (cond ((null? ws) out)
            ((string=? out "") (loop (cdr ws) (s+ "`" (car ws) "`")))
            ((null? (cdr ws)) (loop (cdr ws) (s+ out " or `" (car ws) "`")))
            (else (loop (cdr ws) (s+ out ", `" (car ws) "`"))))))

  ;; guide : String String -> Json     an externalDocs to the guide's heading ANCHOR
  (define (guide anchor description)
    (obj "description" description "url" (s+ guide-url "#" anchor)))

  ;; see : String String -> String     a markdown link to the guide's heading ANCHOR, named NAME
  (define (see name anchor) (s+ "[" name "](" guide-url "#" anchor ")"))

  ;; ref : String String -> Json     a $ref to components' KIND entry NAME
  (define (ref kind name) (obj "$ref" (s+ "#/components/" kind "/" name)))

  (define (sref name) (ref "schemas" name))
  (define (pref name) (ref "parameters" name))
  (define (rref name) (ref "responses" name))

  ;; with : Json String Json ... -> Json     SCHEMA's members, then more
  (define (with schema . kvs) (append schema (apply obj kvs)))

  ;; typed : String String Json ... -> Json     a schema of type T
  (define (typed t . kvs) (apply obj "type" t kvs))

  ;; or-null : String String Json ... -> Json     T or null
  (define (or-null t . kvs) (apply obj "type" (arr t "null") kvs))

  ;; ref-or-null : String -> Json     schema NAME, or null
  (define (ref-or-null name) (obj "anyOf" (arr (sref name) (typed "null"))))

  ;; array-of : Json String Json ... -> Json
  (define (array-of items . kvs) (apply obj "type" "array" "items" items kvs))

  ;; object-schema : (Listof String) Json String Json ... -> Json
  ;; An object with PROPERTIES, REQUIRED of them always there.
  (define (object-schema required properties . kvs)
    (append (obj "type" "object")
            (if (null? required) '() (obj "required" (strings required)))
            (obj "properties" properties)
            (apply obj kvs)))

  ;; closed : Json -> Json     SCHEMA, no member but its properties taken
  (define (closed schema) (with schema "additionalProperties" #f))

  ;; json-content : Json Json -> Json     an application/json content of SCHEMA and EXAMPLE
  (define (json-content schema example)
    (obj "application/json" (obj "schema" schema "example" example)))

  ;; json-response : String Json Json [(Listof (Pair String Json))] -> Json
  (define json-response
    (case-lambda
      ((description schema example) (json-response description schema example '()))
      ((description schema example headers)
       (append (obj "description" description)
               (if (null? headers) '() (obj "headers" headers))
               (obj "content" (json-content schema example))))))

  ;; empty-response : String (Listof (Pair String Json)) -> Json     no body
  (define (empty-response description headers)
    (append (obj "description" description)
            (if (null? headers) '() (obj "headers" headers))))

  ;;; Errors

  ;; codes : (Listof (List String Natural String String))
  ;; Each code an operation names, its status, the status's phrase and its
  ;; detail: (techo errors)' table, written out. The suite holds each
  ;; example made of it to the body (techo errors) makes.
  (define codes
    '(("invalid_json" 400 "Bad Request" "The request body is not valid JSON.")
      ("invalid_request" 400 "Bad Request" "The request is not valid.")
      ("unauthorized" 401 "Unauthorized" "A valid API key is needed.")
      ("invalid_credentials" 401 "Unauthorized" "The email or password is wrong.")
      ("forbidden" 403 "Forbidden" "A key can only regenerate itself.")
      ("not_found" 404 "Not Found" "There is no such thing here.")
      ("unknown_request" 404 "Not Found" "No change carries this request ID.")
      ("too_many_keys" 409 "Conflict" "This account has 100 active keys; revoke one first.")
      ("kind_fixed" 409 "Conflict" "A node's kind cannot be changed.")
      ("wrong_state" 409 "Conflict" "The node's state does not allow this request.")
      ("invalid_parent" 409 "Conflict" "The parent cannot hold this node.")
      ("would_loop" 409 "Conflict" "The move would put a node under itself.")
      ("has_children" 409 "Conflict" "The node still has children.")
      ("not_a_task" 409 "Conflict" "The node is not a Task.")
      ("wrong_status" 409 "Conflict" "The Task's status does not allow this request.")
      ("status_fixed" 409 "Conflict" "A replace cannot change a Task's status or closed time.")
      ("request_id_reused" 409 "Conflict" "The request ID was used for another request.")
      ("cursor_expired" 410 "Gone" "The cursor is no longer valid; start again from the beginning.")
      ("precondition_failed" 412 "Precondition Failed" "The node has changed or already exists; read it again.")
      ("restored" 412 "Precondition Failed" "The data was restored from a backup since you read it; sync again.")
      ("payload_too_large" 413 "Content Too Large" "The request body is too large.")
      ("props_too_large" 413 "Content Too Large" "The props are too large.")
      ("unsupported_media_type" 415 "Unsupported Media Type" "The request body must be application/json.")
      ("precondition_required" 428 "Precondition Required" "A write needs If-Match, or If-None-Match: * to create.")
      ("rate_limited" 429 "Too Many Requests" "Too many login attempts; try again later.")
      ("internal" 500 "Internal Server Error" "Something went wrong on the server.")
      ("unavailable" 503 "Service Unavailable" "The service is busy or not ready; try again soon.")
      ("timeout" 504 "Gateway Timeout" "The request took too long.")))

  ;; code-entry : String -> (List String Natural String String)
  (define (code-entry code)
    (or (assoc code codes) (assertion-violation 'code-entry "no such code here" code)))

  ;; problem-example : String -> Json     the body (techo errors) makes for CODE
  (define (problem-example code)
    (let ((e (code-entry code)))
      (obj "type" "about:blank" "title" (caddr e) "status" (cadr e) "code" code "detail" (cadddr e))))

  ;; problem : String (Listof String) [(Listof (Pair String Json))] -> Json
  ;; A response in the format: the status of CODES (one status for all),
  ;; one of CODES, the first code's body as its example, and HEADERS.
  (define problem
    (case-lambda
      ((description codes) (problem description codes '()))
      ((description codes headers)
       (let ((status (cadr (code-entry (car codes)))))
         (for-each (lambda (c)
                     (unless (= (cadr (code-entry c)) status)
                       (assertion-violation 'problem "the codes of one response share a status" codes)))
                   codes)
         (append
          (obj "description" description)
          (if (null? headers) '() (obj "headers" headers))
          (obj "content"
               (obj "application/problem+json"
                    (obj "schema"
                         (obj "allOf"
                              (arr (sref "Problem")
                                   (obj "properties"
                                        (obj "status" (obj "const" status)
                                             "code" (obj "enum" (strings codes))))))
                         "example" (problem-example (car codes))))))))))

  ;;; Headers on answers, as a response lists them

  (define (header-of name component) (cons name (ref "headers" component)))
  (define www-h (header-of "WWW-Authenticate" "WWW-Authenticate"))
  (define retry-h (header-of "Retry-After" "Retry-After"))
  (define etag-h (header-of "ETag" "ETag"))
  (define etag-unless-replay-h (header-of "ETag" "ETagUnlessReplay"))
  (define location-h (header-of "Location" "Location"))
  (define mark-h (header-of "Techo-Mark" "TechoMark"))
  (define mark-if-read-h (header-of "Techo-Mark" "TechoMarkIfRead"))
  (define echo-h (header-of "Techo-Request-Id" "RequestIdEcho"))
  (define replayed-h (header-of "Techo-Replayed" "Replayed"))
  (define replayed-always-h (header-of "Techo-Replayed" "ReplayedAlways"))
  (define no-store-h (header-of "Cache-Control" "NoStore"))
  (define no-store-on-replay-h (header-of "Cache-Control" "NoStoreOnReplay"))

  ;; replayable : String String Json Boolean -> Json
  ;; The 200 of a route that takes Techo-Request-Id: schema NAME's answer,
  ;; with its ETag when ETAG?; or, on a replay, the feed's item for the
  ;; change the request made, Techo-Replayed and Cache-Control: no-store,
  ;; and no ETag.
  (define (replayable description name example etag? . after)
    (json-response
     (s+ description " Or a replay: the feed's item for the change this request made, with"
         " `Techo-Replayed: true`, and no `ETag`."
         (if (null? after) "" (s+ " " (car after))))
     (obj "oneOf" (arr (sref name) (sref "FeedItem")))
     example
     (append (if etag? (list etag-unless-replay-h) '())
             (list mark-h echo-h replayed-h no-store-on-replay-h))))

  ;; replay-only : Json -> Json
  ;; The 200 of a route whose own answer is a 204: only ever a replay, of
  ;; EXAMPLE.
  (define (replay-only example)
    (json-response "A replay: the feed's item for the change this request made. Nothing was changed."
                   (sref "FeedItem") example
                   (list mark-h echo-h replayed-always-h no-store-h)))

  ;;; Examples: the guide's, where it has one; else the shape of a real answer

  (define id-1 "0193a5c0-9000-7000-8000-000000000001")
  (define id-2 "0193a5c0-9000-7000-8000-000000000002")
  (define id-4 "0193a5c0-9000-7000-8000-000000000004")
  (define request-id-example "5f0c2f6e-8f0a-4c56-9d3b-2a1e7b9c4d10")
  (define mark-example "3f9a1c0be77d2a54")
  (define t0 1795515226123)

  ;; node-example : String String String Natural Natural (U String #f) Json -> Json
  ;; A Note-like node ID of KIND in STATE at REVISION, updated UPDATED,
  ;; with BODY (#f: without its body) and PROPS.
  (define (node-example id kind state revision updated body props title tags)
    (append (obj "id" id "kind" kind "state" state "parent" 'null "title" title)
            (if body (obj "body" body) '())
            (obj "content_type" "text/org" "props" props "tags" tags
                 "revision" revision "created" t0 "updated" updated)))

  (define note-example
    (node-example id-1 "note" "active" 1 t0 "* apples\n* pears" '() "Shopping" (arr "errands")))
  (define note-replaced-example
    (node-example id-1 "note" "active" 2 1795515300000 "* apples\n* pears" '() "Shopping" (arr "errands")))
  (define note-trashed-example
    (node-example id-1 "note" "trashed" 3 1795515400000 #f '() "Shopping" (arr "errands")))
  ;; set-member : Json String Json -> Json     object J with member NAME's value VALUE
  (define (set-member j name value)
    (map (lambda (m) (if (string=? (car m) name) (cons name value) m)) j))

  (define note-moved-example
    (set-member (node-example id-1 "note" "active" 4 1795515400000 #f '() "Shopping" (arr "errands"))
                "parent" id-2))
  ;; task-example : String -> Json     a Task at STATUS; closed unless it is TODO
  (define (task-example status)
    (node-example id-4 "task" "active" 4 1795515400000 #f
                  (if (string=? status "TODO")
                      (obj "status" status "deadline" "2026-12-01")
                      (obj "status" status "closed" 1795515400000 "deadline" "2026-12-01"))
                  "Call the bank" (arr)))

  ;; feed-node : Json Natural -> Json     NODE, without its body, as the feed shows it
  (define (feed-node node snapshot) (with node "snapshot" snapshot))

  (define shopping-now
    (feed-node (node-example id-1 "note" "active" 3 1795515300000 #f '() "Shopping" (arr)) 3))

  (define feed-item-update-example
    (obj "seq" 18 "op" "update" "id" id-1 "revision" 3 "created" 1795515300000
         "request" request-id-example "node" shopping-now))
  (define feed-item-link-example
    (obj "seq" 17 "op" "link" "id" id-1 "revision" 2 "created" 1795515280000
         "link" (obj "type" "mentions" "target" id-2) "request" 'null "node" shopping-now))
  (define feed-item-unlink-example
    (obj "seq" 19 "op" "unlink" "id" id-1 "revision" 3 "created" 1795515400000
         "link" (obj "type" "mentions" "target" id-2) "request" request-id-example "node" shopping-now))
  (define feed-item-purge-example
    (obj "seq" 20 "op" "purge" "id" id-1 "revision" 5 "created" 1795515500000
         "request" request-id-example "node" 'null))

  (define key-laptop
    (obj "id" "0193a5c0-8000-7000-8000-000000000001" "name" "laptop" "created" t0
         "last_used" 1795601626123 "revoked" 'null))
  (define key-phone
    (obj "id" "0193a5c0-8000-7000-8000-000000000002" "name" "phone" "created" 1795515300000
         "last_used" 'null "revoked" 'null))

  (define contact-props-example
    (obj "name" (obj "components" (arr (obj "kind" "given" "value" "Ada") (obj "kind" "surname" "value" "Lovelace")))
         "emails" (obj "e1" (obj "address" "ada@example.com" "contexts" (obj "work" #t) "pref" 1))
         "phones" (obj "p1" (obj "number" "+44 20 7946 0000" "features" (obj "mobile" #t)))
         "speakToAs" (obj "pronouns" (obj "k1" (obj "pronouns" "she/her")))))

  (define task-props-example
    (obj "status" "DONE" "closed" t0 "deadline" "2026-12-01" "scheduled" "2026-11-30T09:00"))

  (define changes-cursor "00000000000000120000000000000012dcb7ef5c130781745d1c0a3f9e2b4471")

  ;;; Patterns: each proved by hand against the source's own check (the
  ;;; build record says how), and read by the suite through
  ;;; (openapi-pattern): keep to the forms it lists.

  (define uuid-pattern "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
  (define v7-pattern "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$")
  (define lower-uuid-pattern "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
  (define mark-pattern "^[0-7][0-9a-f]{15}$")
  (define etag-pattern "^\"[1-9][0-9]{0,15}\"$")
  (define when-pattern "^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9]{2}:[0-9]{2}(:[0-9]{2}Z)?)?$")
  (define content-type-pattern "^[ -~]*/[ -~]*$")
  (define link-cursor-pattern
    "^(related|mentions|blocks):[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-7[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$")
  (define secret-pattern "^techo_[0-9a-f]{64}$")
  (define id-key-pattern "^[A-Za-z0-9_-]+$")

  (define kinds '("project" "journal" "note" "task" "contact"))
  (define states '("active" "archived" "trashed"))
  (define link-types '("blocks" "mentions" "related"))

  ;; A whole key, plainly made up (the hex digits in order, four times):
  ;; the guide shows one cut short, as techo_9f2c....
  (define secret-example (s+ "techo_" "0123456789abcdef" "0123456789abcdef" "0123456789abcdef" "0123456789abcdef"))

  ;;; Contact props (RFC 9553's names and shapes, as (techo contact) takes them)

  ;; contact-schemas : Boolean -> (Listof (Pair String Json))
  ;; A Contact's props and every object in them. For a request (INPUT?):
  ;; each object closed, a word one of its list, a string not empty, a map,
  ;; a list and a set never empty, a nested object's @type taken when it
  ;; names its type; the ...Input names. For an answer: each object open,
  ;; a word any string (a later Techo may add words), @type never sent.
  (define (contact-schemas input?)
    (define (name n) (s+ "Contact" n (if input? "Input" "")))
    (define (r n) (sref (name n)))
    (define a-text
      (if input?
          (typed "string" "minLength" 1 "maxLength" 1000
                 "description" "Not empty or only white space; no control character, U+2028 or U+2029.")
          (typed "string")))
    (define (word . ws)
      (if input?
          (typed "string" "enum" (strings ws))
          (typed "string" "description" (s+ "One of " (words ws) " today: show or keep a word you do not know."))))
    (define a-pref (typed "integer" "minimum" 1 "maximum" 100 "description" "1 is the most preferred."))
    (define a-flag (typed "boolean"))
    (define a-uri
      (if input?
          (typed "string" "format" "uri" "minLength" 1 "maxLength" 1000
                 "description" "A URI with a scheme, in ASCII. Any scheme is taken: check it before you open one.")
          (typed "string" "format" "uri")))
    ;; jsobject : (U String #f) (Listof String) Json (Listof (Listof String)) -> Json
    ;; An object of RFC 9553's TYPE (#f: the props themselves), its REQUIRED
    ;; members, PROPERTIES, and ONE-OF-EACH: lists of members, one of each
    ;; list needed (a request's rule).
    (define (jsobject type required properties one-of-each)
      (append (obj "type" "object")
              (if (null? required) '() (obj "required" (strings required)))
              (obj "properties"
                   (if (and input? type) (append properties (obj "@type" (obj "const" type))) properties))
              (if input? (obj "additionalProperties" #f) '())
              (if (and input? type) (obj "minProperties" 1) '())
              (if (and input? (pair? one-of-each))
                  (obj "anyOf" (list->vector (map (lambda (n) (obj "required" (strings (list n)))) one-of-each)))
                  '())))
    (define (id-map n)
      (if input?
          (obj "type" "object"
               "description" "A map, keyed by an id you choose: 1 to 255 of letters, digits, - and _."
               "propertyNames" (typed "string" "minLength" 1 "maxLength" 255 "pattern" id-key-pattern)
               "minProperties" 1
               "additionalProperties" (r n))
          (obj "type" "object" "description" "A map, keyed by an id the client chose." "additionalProperties" (r n))))
    (define (list-of n)
      (if input? (array-of (r n) "minItems" 1) (array-of (r n))))
    (define (set-of . ws)
      (append (obj "type" "object"
                   "description" "A set: each member's value is true."
                   "properties" (apply append (map (lambda (w) (obj w (obj "const" #t))) ws)))
              (if input? (obj "additionalProperties" #f "minProperties" 1) '())))
    (list
     (cons (name "Props")
           (with (jsobject #f '()
                           (obj "kind" (word "individual" "org" "location")
                                "name" (r "Name")
                                "organizations" (id-map "Organization")
                                "titles" (id-map "Title")
                                "emails" (id-map "Email")
                                "phones" (id-map "Phone")
                                "addresses" (id-map "Address")
                                "anniversaries" (id-map "Anniversary")
                                "links" (id-map "Link")
                                "onlineServices" (id-map "OnlineService")
                                "speakToAs" (r "SpeakToAs"))
                           '())
                 "description"
                 (if input?
                     (text "A Contact's props: part of JSContact (RFC 9553), its names and shapes."
                           "Every member is optional, and {} is a Contact. A member not listed is a 400."
                           "A title's `organizationId` must be a key of `organizations`."
                           (s+ "Where Techo is stricter than JSContact: " (see "A Contact" "a-contact") "."))
                     (text "A Contact's props: part of JSContact (RFC 9553), its names and shapes."
                           "The contact's full name is the node's `title`. Techo will add members:"
                           "send back what you do not know."))))
     (cons (name "Name") (jsobject "Name" '("components") (obj "components" (list-of "NameComponent") "isOrdered" a-flag) '()))
     (cons (name "NameComponent")
           (jsobject "NameComponent" '("kind" "value")
                     (obj "kind" (word "title" "given" "given2" "surname" "surname2" "credential" "generation")
                          "value" a-text)
                     '()))
     (cons (name "Organization")
           (jsobject "Organization" '()
                     (obj "name" a-text "units" (list-of "OrgUnit") "contexts" (r "Contexts"))
                     '("name" "units")))
     (cons (name "OrgUnit") (jsobject "OrgUnit" '("name") (obj "name" a-text) '()))
     (cons (name "Title")
           (jsobject "Title" '("name")
                     (obj "name" a-text "kind" (word "title" "role")
                          "organizationId" (if input?
                                               (typed "string" "minLength" 1 "maxLength" 255 "pattern" id-key-pattern)
                                               (typed "string")))
                     '()))
     (cons (name "Email")
           (jsobject "EmailAddress" '("address")
                     (obj "address" (if input?
                                        (typed "string" "minLength" 3 "maxLength" 254
                                               "description" "Plain name@domain, in ASCII: no quoted name, no brackets.")
                                        (typed "string"))
                          "contexts" (r "Contexts") "pref" a-pref "label" a-text)
                     '()))
     (cons (name "Phone")
           (jsobject "Phone" '("number")
                     (obj "number" a-text "features" (r "PhoneFeatures") "contexts" (r "Contexts")
                          "pref" a-pref "label" a-text)
                     '()))
     (cons (name "Address")
           (jsobject "Address" '()
                     (obj "components" (list-of "AddressComponent")
                          "isOrdered" a-flag
                          "countryCode" (if input?
                                            (typed "string" "minLength" 2 "maxLength" 2 "pattern" "^[A-Z]{2}$"
                                                   "description" "Two capital letters. Techo does not check the country exists.")
                                            (typed "string"))
                          "full" (if input?
                                     (typed "string" "minLength" 1 "maxLength" 1000
                                            "description" "The one string that may hold a line break: \\n, never \\r\\n.")
                                     (typed "string"))
                          "contexts" (r "AddressContexts")
                          "pref" a-pref)
                     '("components" "countryCode" "full")))
     (cons (name "AddressComponent")
           (jsobject "AddressComponent" '("kind" "value")
                     (obj "kind" (word "room" "apartment" "floor" "building" "number" "name" "block" "subdistrict"
                                       "district" "locality" "region" "postcode" "country" "direction" "landmark"
                                       "postOfficeBox")
                          "value" a-text)
                     '()))
     (cons (name "Anniversary")
           (jsobject "Anniversary" '("kind" "date")
                     (obj "kind" (word "birth" "death" "wedding") "date" (r "PartialDate"))
                     '()))
     (cons (name "PartialDate")
           (with (jsobject "PartialDate" '()
                           (obj "year" (typed "integer" "minimum" 1 "maximum" 9999)
                                "month" (typed "integer" "minimum" 1 "maximum" 12)
                                "day" (typed "integer" "minimum" 1 "maximum" 31))
                           '())
                 "description"
                 "A year alone, a year and a month, or a month and a day with no year; a real date. 29 February with no year is one."))
     (cons (name "Link")
           (jsobject "Link" '("uri")
                     (obj "uri" a-uri "kind" (word "contact") "contexts" (r "Contexts") "pref" a-pref "label" a-text)
                     '()))
     (cons (name "OnlineService")
           (jsobject "OnlineService" '()
                     (obj "service" a-text "uri" a-uri "user" a-text "contexts" (r "Contexts") "pref" a-pref "label" a-text)
                     '("uri" "user")))
     (cons (name "SpeakToAs")
           (jsobject "SpeakToAs" '()
                     (obj "grammaticalGender" (word "animate" "common" "feminine" "inanimate" "masculine" "neuter")
                          "pronouns" (id-map "Pronouns"))
                     '("grammaticalGender" "pronouns")))
     (cons (name "Pronouns")
           (jsobject "Pronouns" '("pronouns") (obj "pronouns" a-text "contexts" (r "Contexts") "pref" a-pref) '()))
     (cons (name "Contexts") (set-of "private" "work"))
     (cons (name "AddressContexts") (set-of "private" "work" "billing" "delivery"))
     (cons (name "PhoneFeatures")
           (set-of "mobile" "voice" "text" "video" "main-number" "textphone" "fax" "pager"))))

  ;;; The schemas

  (define (props-name kind input?)
    (s+ (string-upcase (substring kind 0 1)) (substring kind 1 (string-length kind)) "Props" (if input? "Input" "")))

  ;; kind-branches : Boolean -> Json
  ;; One schema for each kind: its kind, and its props as that kind takes
  ;; them (a request's when INPUT?). An answer's branch requires kind, so
  ;; no value fits two branches (a tool that picks a branch by kind needs
  ;; that; the outside linter asked for it). A request's does not: a
  ;; replace may leave kind out.
  (define (kind-branches input?)
    (list->vector
     (map (lambda (k)
            (let ((properties (obj "kind" (obj "const" k) "props" (sref (props-name k input?)))))
              (if input?
                  (obj "properties" properties)
                  (obj "required" (arr "kind") "properties" properties))))
          kinds)))

  (define id-schema (typed "string" "format" "uuid" "pattern" v7-pattern))

  (define title-schema
    (typed "string" "maxLength" 1000
           "description" "Up to 1,000 characters; may be empty; kept as sent. No U+0000."))
  (define body-schema
    (typed "string"
           "description" "Up to 1 MiB (1,048,576 bytes of UTF-8); may be empty; kept as sent. No U+0000."))
  (define content-type-schema
    (typed "string" "minLength" 1 "maxLength" 255 "pattern" content-type-pattern
           "description" "What the body is, such as text/org: printable ASCII with a /. Techo does nothing with it."))

  ;; node-content : Boolean -> Json     a create's members (CREATE?) or a replace's
  (define (node-content create?)
    (append
     (obj "type" "object"
          "required" (strings (if create? '("kind" "title" "body" "content_type") '("title" "body" "content_type")))
          "properties"
          (append (obj "kind" (typed "string" "enum" (strings kinds)
                                     "description" (if create?
                                                       "Set now; it never changes."
                                                       "May be left out. Given, it must be the node's own: else a 409 kind_fixed."))
                       "title" title-schema
                       "body" body-schema
                       "content_type" content-type-schema
                       "props" (typed "object"
                                      "description"
                                      (if create?
                                          "The kind's props (see the ...PropsInput schemas). Left out: {}. At most 4,096 bytes as stored: else a 413."
                                          "The kind's props, all of them. Left out: the node's are kept. {} clears them. A Task's status and closed are kept, and another value is a 409 status_fixed."))
                       "tags" (with (sref "TagListInput")
                                    "description" (if create?
                                                      "Left out: none."
                                                      "Left out: the node's are kept. [] clears them. A list replaces them whole.")))
                  (if create?
                      (obj "parent" (or-null "string" "format" "uuid" "pattern" v7-pattern
                                             "description" "A Project or Journal to make it in, or null for the top level."))
                      '()))
          "additionalProperties" #f
          "anyOf" (kind-branches #t))
     (obj "description"
          (if create?
              "A create's body, with If-None-Match: *. The props must suit `kind`."
              "A replace's body, with If-Match. The props must suit the node's kind. `id`, `revision`, the times and `parent` are a 400."))))

  ;; page : String Json -> Json     a page of ITEMS, its next as NEXT
  (define (page items next)
    (obj "allOf" (arr (sref "Page") (obj "properties" (obj "items" (array-of items) "next" next)))))

  (define schemas
    (append
     (list
      (cons "Problem"
            (object-schema '("type" "title" "status" "code" "detail")
                           (obj "type" (typed "string" "const" "about:blank")
                                "title" (typed "string" "description" "The status's standard name.")
                                "status" (typed "integer" "description" "The HTTP status again." "minimum" 400 "maximum" 599)
                                "code" (typed "string" "description" "Techo's own word. Switch on this.")
                                "detail" (typed "string" "description" "A plain sentence, for a person."))
                           "description"
                           (text "An error: RFC 9457 problem details, with Techo's own `code`."
                                 "Switch on `code`. Show `detail` to a person; do not parse it.")))
      (cons "Time"
            (typed "integer" "description" "Whole milliseconds since 1970, UTC." "minimum" 0
                   "examples" (arr t0)))
      (cons "When"
            (typed "string" "minLength" 10 "maxLength" 20 "pattern" when-pattern
                   "description"
                   (text "A date, a local time or a moment, as you set it: `2026-12-01`, `2026-12-01T15:00`"
                         "or `2026-12-01T20:00:00Z`. A real date, hours 00 to 23, minutes and seconds 00 to 59."
                         "Techo stores it as sent, and never converts or compares it.")
                   "examples" (arr "2026-12-01" "2026-12-01T15:00" "2026-12-01T20:00:00Z")))
      (cons "Health"
            (object-schema '("status") (obj "status" (typed "string" "const" "ok"))))
      (cons "Account"
            (object-schema '("id" "username" "email" "created")
                           (obj "id" (typed "string" "format" "uuid"
                                            "description" "The account's id. It never changes, a restore's too.")
                                "username" (typed "string")
                                "email" (typed "string" "description" "As stored: one `@`, no blanks. It may hold letters outside ASCII.")
                                "created" (with (sref "Time") "description" "When the account was made."))))
      (cons "Key"
            (object-schema '("id" "name" "created" "last_used" "revoked")
                           (obj "id" (typed "string" "format" "uuid" "description" "The key's id. Not the secret.")
                                "name" (typed "string" "minLength" 1 "maxLength" 64
                                              "description" "The device it was made for.")
                                "created" (sref "Time")
                                "last_used" (or-null "integer" "minimum" 0
                                                     "description" "The last time this key changed something, to the day; null if never. Reads do not count.")
                                "revoked" (or-null "integer" "minimum" 0
                                                   "description" "When it was revoked; null while it works."))
                           "description" "An API key, never its secret."))
      (cons "KeyWithSecret"
            (obj "description" "A key and its secret, shown this once."
                 "allOf" (arr (sref "Key")
                              (object-schema '("key")
                                             (obj "key" (typed "string" "minLength" 70 "maxLength" 70 "pattern" secret-pattern
                                                               "description" "The secret: send it as `Authorization: Bearer ...`. Keep it: it is never shown again."))))))
      (cons "Page"
            (object-schema '("items" "next")
                           (obj "items" (typed "array")
                                "next" (obj "description" "Pass it as `after` for the next page; null on the last."))
                           "description" "A page of a list."))
      (cons "KeyPage" (page (sref "Key") (or-null "string" "format" "uuid")))
      (cons "Tag" (typed "string" "minLength" 1 "maxLength" 64 "description" "A tag as Techo stores it: its one form."))
      (cons "TagInput"
            (typed "string" "minLength" 1 "maxLength" 256
                   "description"
                   (text "A tag as sent: folded to its stored form (NFKC, lower case, dashes and spaces as -)."
                         (s+ "At most 64 characters once stored. Some characters are refused: see " (see "Tags" "tags") "."))))
      (cons "TagListInput" (array-of (sref "TagInput") "maxItems" 50 "description" "At most 50, counted as sent."))
      (cons "ProjectProps" (typed "object" "description" "A Project's props: none today, {}."))
      (cons "JournalProps" (typed "object" "description" "A Journal's props: none today, {}."))
      (cons "NoteProps" (object-schema '() (obj "at" (with (sref "When") "description" "When the note is about."))))
      (cons "TaskProps"
            (object-schema '("status")
                           (obj "status" (typed "string" "description" "`TODO`, `DONE` or `WONTDO` today.")
                                "closed" (with (sref "Time") "description" "When it stopped being TODO. Not there while it is TODO.")
                                "deadline" (sref "When")
                                "scheduled" (sref "When"))
                           "description" "A Task's props. A command changes the status, never a replace."))
      (cons "ProjectPropsInput" (closed (typed "object" "description" "A Project takes none: {}.")))
      (cons "JournalPropsInput" (closed (typed "object" "description" "A Journal takes none: {}.")))
      (cons "NotePropsInput" (closed (object-schema '() (obj "at" (sref "When")))))
      (cons "TaskPropsInput"
            (closed (object-schema '()
                                   (obj "status" (typed "string" "enum" (arr "TODO" "DONE" "WONTDO")
                                                        "description" "On a create: TODO unless you say. On a replace: the Task's own, or left out.")
                                        "closed" (typed "integer" "minimum" 0 "maximum" 9007199254740991
                                                        "description" "Only when you make a Task that is already DONE or WONTDO; on a replace, the Task's own, or left out.")
                                        "deadline" (sref "When")
                                        "scheduled" (sref "When")))))
      (cons "NodeSummary"
            (append
             (object-schema '("id" "kind" "state" "parent" "title" "content_type" "props" "tags" "revision" "created" "updated")
                            (obj "id" (typed "string" "format" "uuid" "description" "A UUID of version 7, which you made. Answered in lower case.")
                                 "kind" (typed "string" "enum" (strings kinds) "description" "Set when the node is made; it never changes.")
                                 "state" (typed "string" "enum" (strings states))
                                 "parent" (or-null "string" "format" "uuid"
                                                   "description" "The Project or Journal it is in; null at the top level.")
                                 "title" (typed "string" "maxLength" 1000)
                                 "content_type" (typed "string" "minLength" 1 "maxLength" 255)
                                 "props" (typed "object" "description" "What is particular to the kind: its kind's props schema.")
                                 "tags" (array-of (sref "Tag") "maxItems" 50 "description" "Sorted by code point; [] for none.")
                                 "revision" (typed "integer" "minimum" 1
                                                   "description" "1 when made, one more after every change. Send it back in If-Match.")
                                 "created" (sref "Time")
                                 "updated" (with (sref "Time") "description" "Changes only when revision does.")))
             (obj "description" "A node without its body, as a list, a change of state, a move and a Task's command answer it."
                  "oneOf" (kind-branches #f))))
      (cons "Node"
            (obj "description" "A node whole, with its body."
                 "allOf" (arr (sref "NodeSummary") (object-schema '("body") (obj "body" (typed "string"))))))
      (cons "NodeCreate" (node-content #t))
      (cons "NodeReplace" (node-content #f))
      (cons "NodePage" (page (sref "NodeSummary") (or-null "string" "format" "uuid")))
      (cons "MoveRequest"
            (closed (object-schema '("parent")
                                   (obj "parent" (or-null "string" "format" "uuid" "pattern" v7-pattern
                                                          "description" "The new parent's id, or null for the top level."))
                                   "description" "Exactly one member, `parent`. At most 16 KiB.")))
      (cons "Moved"
            (object-schema '("moved" "left")
                           (obj "moved" (typed "integer" "minimum" 0 "maximum" 1000
                                               "description" "How many moved: at most 1,000 a call. Call again until it is 0.")
                                "left" (typed "integer" "minimum" 0 "description" "How many are still inside."))))
      (cons "RevisionSummary"
            (object-schema '("revision" "title" "content_type" "props" "created")
                           (obj "revision" (typed "integer" "minimum" 1)
                                "title" (typed "string")
                                "content_type" (typed "string")
                                "props" (typed "object" "description" "As the node's kind takes them, a Task's status filled in.")
                                "created" (sref "Time"))
                           "description" "A kept copy of a node's content, without its body or tags."))
      (cons "Revision"
            (obj "description" "A kept copy of a node's content, whole."
                 "allOf" (arr (sref "RevisionSummary")
                              (object-schema '("body" "tags") (obj "body" (typed "string") "tags" (array-of (sref "Tag")))))))
      (cons "RevisionPage" (page (sref "RevisionSummary") (or-null "integer" "minimum" 1)))
      (cons "Link"
            (object-schema '("source" "type" "target" "created")
                           (obj "source" (typed "string" "format" "uuid")
                                "type" (typed "string" "enum" (strings link-types))
                                "target" (typed "string" "format" "uuid")
                                "created" (with (sref "Time") "description" "When it was first made."))
                           "description" "One node pointing at another."))
      (cons "LinkItem"
            (object-schema '("type" "created" "node")
                           (obj "type" (typed "string" "enum" (strings link-types))
                                "created" (sref "Time")
                                "node" (with (sref "NodeSummary") "description" "The node at the other end, without its body."))))
      (cons "LinkPage"
            (page (sref "LinkItem")
                  (or-null "string" "pattern" link-cursor-pattern "description" "A type and an id, as mentions:<id>.")))
      (cons "TagCount"
            (object-schema '("tag" "count")
                           (obj "tag" (sref "Tag")
                                "count" (typed "integer" "minimum" 1 "maximum" 1000
                                               "description" "How many nodes carry it, in every state. 1000 means 1,000 or more."))))
      (cons "TagPage" (page (sref "TagCount") (or-null "string" "description" "A tag: percent-encode it as after.")))
      (cons "RenameRequest"
            (closed (object-schema '("from" "to") (obj "from" (sref "TagInput") "to" (sref "TagInput"))
                                   "description" "Exactly `from` and `to`, at most 16 KiB. One tag once stored is a 400.")))
      (cons "RemoveRequest"
            (closed (object-schema '("tag") (obj "tag" (sref "TagInput")) "description" "Exactly `tag`, at most 16 KiB.")))
      (cons "Renamed"
            (object-schema '("renamed" "left")
                           (obj "renamed" (typed "integer" "minimum" 0 "maximum" 500)
                                "left" (typed "integer" "minimum" 0 "description" "Call again until it is 0."))))
      (cons "Removed"
            (object-schema '("removed" "left")
                           (obj "removed" (typed "integer" "minimum" 0 "maximum" 500)
                                "left" (typed "integer" "minimum" 0 "description" "Call again until it is 0."))))
      (cons "NormaliseRequest"
            (closed (object-schema '("tags")
                                   (obj "tags" (array-of (typed "string") "maxItems" 50
                                                         "description" "Words of any length: one over 256 characters is answered null."))
                                   "description" "Exactly `tags`, at most 16 KiB.")))
      (cons "Stored"
            (object-schema '("stored")
                           (obj "stored" (array-of (or-null "string" "minLength" 1 "maxLength" 64)
                                                   "description" "One entry for each word sent, in order: its stored form, or null when Techo refuses it as a tag."))))
      (cons "SearchItem"
            (obj "allOf" (arr (sref "NodeSummary")
                              (object-schema '("excerpt")
                                             (obj "excerpt" (typed "string" "maxLength" 240
                                                                   "description" "Up to 240 characters of the body around the first match, or its opening; \"\" for an empty body."))))))
      (cons "SearchPage" (page (sref "SearchItem") (or-null "string" "format" "uuid")))
      (cons "LinkEdge"
            (object-schema '("type" "target")
                           (obj "type" (typed "string" "enum" (strings link-types)) "target" (typed "string" "format" "uuid"))))
      (cons "FeedNode"
            (obj "description" "The node as it is now, without its body."
                 "allOf" (arr (sref "NodeSummary")
                              (object-schema '("snapshot")
                                             (obj "snapshot" (typed "integer" "minimum" 1
                                                                    "description" "The revision of its newest kept content. The body changed after revision R only if this is above R."))))))
      (cons "FeedItem"
            (object-schema '("seq" "op" "id" "revision" "created" "request" "node")
                           (obj "seq" (typed "integer" "minimum" 1 "description" "The change's number in your account: 1, 2, 3, none skipped.")
                                "op" (typed "string"
                                            "description"
                                            (s+ "What happened: "
                                                (words '("create" "update" "restore" "archive" "unarchive" "trash" "untrash"
                                                         "move" "tags" "done" "wontdo" "reopen" "link" "unlink" "purge"))
                                                " today. Treat a word you do not know as \"this node changed\"."))
                                "id" (typed "string" "format" "uuid" "description" "The node.")
                                "revision" (typed "integer" "minimum" 1 "description" "The node's revision at that change. Do not send it as If-Match.")
                                "created" (with (sref "Time") "description" "When it happened.")
                                "link" (obj "anyOf" (arr (sref "LinkEdge") (typed "null"))
                                            "description" "On link and unlink only: the edge, from id to target. null on a change from before the feed had it.")
                                "request" (or-null "string" "pattern" lower-uuid-pattern
                                                   "description" "The request ID of the write that made it, or null.")
                                "node" (obj "anyOf" (arr (sref "FeedNode") (typed "null"))
                                            "description" "The node as it is now, or null once it is deleted."))
                           "description" "One change to a node. An item may gain members: ignore one you do not know."))
      (cons "ChangesPage"
            (object-schema '("items" "cursor" "latest")
                           (obj "items" (array-of (sref "FeedItem"))
                                "cursor" (typed "string" "minLength" 1 "maxLength" 255
                                                "description" "Pass it as the next after. Never null; an empty page gives your after back.")
                                "latest" (object-schema '("seq") (obj "seq" (typed "integer" "minimum" 0
                                                                                   "description" "The newest change's seq, read with the items."))))))
      (cons "Latest"
            (object-schema '("cursor" "seq")
                           (obj "cursor" (typed "string" "minLength" 1 "maxLength" 255)
                                "seq" (typed "integer" "minimum" 0 "description" "The newest change's seq; 0 with no change yet."))))
      (cons "LoginRequest"
            (closed (object-schema '("email" "password" "name")
                                   (obj "email" (typed "string"
                                                       "description" "Its ASCII letters are not case sensitive. It may hold letters outside ASCII.")
                                        "password" (typed "string" "description" "Case sensitive, all of it. At most 1,024 bytes.")
                                        "name" (typed "string" "minLength" 1 "maxLength" 64
                                                      "description" "The new key's name, such as the device. No control character."))
                                   "description" "Exactly these three. At most 16 KiB."))))
     (contact-schemas #f)
     (contact-schemas #t)))

  ;;; Parameters

  ;; param : String String Boolean Json String Json -> Json
  (define (param name in required? schema description example)
    (append (obj "name" name "in" in)
            (if required? (obj "required" #t) '())
            (obj "description" description "schema" schema "example" example)))

  (define v7-inner (substring v7-pattern 1 (- (string-length v7-pattern) 1)))
  (define max-revision 9007199254740992)

  (define parameters
    (obj
     "NodeId" (param "id" "path" #t id-schema
                     "The node's id: a UUID of version 7, which you make. Upper and lower case are the same node." id-1)
     "KeyId" (param "id" "path" #t (typed "string" "format" "uuid" "pattern" uuid-pattern)
                    "The key's id: a UUID, either case." "0193a5c0-8000-7000-8000-000000000002")
     "RequestIdPath" (param "id" "path" #t (typed "string" "minLength" 36 "maxLength" 36 "pattern" lower-uuid-pattern)
                            "A request ID: 36 characters, lower-case hex." request-id-example)
     "RevisionNumber" (param "n" "path" #t (typed "integer" "minimum" 1 "maximum" max-revision)
                             "A revision number: digits, no leading zero." 1)
     "LinkType" (param "type" "path" #t (typed "string" "enum" (strings link-types))
                       "The link's type. Techo treats the three alike." "mentions")
     "LinkTarget" (param "target" "path" #t id-schema "The node the link points at. Not the node itself." id-2)
     "Limit" (param "limit" "query" #f (typed "integer" "minimum" 1 "default" 50)
                    "How many, 1 or more. Over 100 counts as 100." 50)
     "KeysAfter" (param "after" "query" #f (typed "string" "format" "uuid" "pattern" uuid-pattern)
                        "A page's `next`: the page starts after this key." "0193a5c0-8000-7000-8000-000000000001")
     "NodesAfter" (param "after" "query" #f id-schema
                         "A page's `next`: the page starts after this node." id-1)
     "RevisionsAfter" (param "after" "query" #f (typed "integer" "minimum" 1 "maximum" max-revision)
                             "A page's `next`: the page starts below this revision." 2)
     "LinksAfter" (param "after" "query" #f (typed "string" "maxLength" 45 "pattern" link-cursor-pattern)
                         "A page's `next`: a type and an id, as `mentions:<id>`. With `type`, of that type."
                         (s+ "mentions:" id-2))
     "TagsAfter" (param "after" "query" #f (typed "string" "minLength" 1 "maxLength" 256)
                        "A page's `next`: a tag. Percent-encode it, `+` as `%2B`." "errands")
     "ChangesAfter" (param "after" "query" #f (typed "string" "minLength" 1 "maxLength" 255)
                           (text "A cursor, exactly as an answer gave it. Never build or edit one. Left out: from your first change."
                                 "Treat it as opaque text of up to 255 characters. One from an older Techo is still sent: it gets the 410 that tells you to sync again.")
                           changes-cursor)
     "State" (param "state" "query" #f (typed "string" "enum" (strings states) "default" "active")
                    "Which state to list: one a call." "archived")
     "Parent" (param "parent" "query" #f (typed "string" "pattern" (s+ "^(null|" v7-inner ")$"))
                     "One node's children, or `null` for the top level. Left out: every node, wherever it is." "null")
     "TagFilter" (append (param "tag" "query" #f (array-of (sref "TagInput") "maxItems" 10)
                                "Only the nodes that carry every tag named, each folded as a stored tag is. At most 10."
                                (arr "errands" "home-life"))
                         (obj "style" "form" "explode" #t))
     "Direction" (param "direction" "query" #f (typed "string" "enum" (arr "out" "in") "default" "out")
                        "`out`: what the node points at. `in`: what points at it." "in")
     "LinkTypeFilter" (param "type" "query" #f (typed "string" "enum" (strings link-types))
                             "One type only. Left out: all three." "mentions")
     "SearchQ" (param "q" "query" #t (typed "string" "minLength" 1 "maxLength" 256)
                      (text "The words to find: every one must be there. `\"a phrase\"` finds words side by side;"
                            "one `prefix*` a query. 1 to 256 characters, at most 10 terms and 16 words."
                            (s+ "Percent-encode it. " (see "Search" "search") " has the rest."))
                      "apples \"green pears\"")
     "SearchKind" (param "kind" "query" #f (typed "string" "enum" (strings kinds))
                         "One kind only. Left out: every kind." "note")
     "IfMatch" (param "If-Match" "header" #t (typed "string" "pattern" etag-pattern)
                      "The revision you expect, in quotes: only if the node is still at it. Build it from the JSON's `revision`."
                      "\"7\"")
     "IfMatchToReplace" (param "If-Match" "header" #f (typed "string" "pattern" etag-pattern)
                               "To replace: the revision you expect, in quotes. Send this or If-None-Match, not both."
                               "\"7\"")
     "IfNoneMatch" (param "If-None-Match" "header" #f (typed "string" "const" "*")
                          "To make: `*`, only if the id is not used yet. Send this or If-Match, not both." "*")
     "RequestId" (param "Techo-Request-Id" "header" #f
                        (typed "string" "minLength" 36 "maxLength" 36 "pattern" lower-uuid-pattern)
                        (text "A UUID you make, lower-case hex, any version: the same on every copy of one request,"
                              "a new one for a new request. Sending it again is then safe: applied once, replayed after."
                              (s+ "How to rely on it: " (see "Request IDs" "request-ids") "."))
                        request-id-example)
     "Mark" (param "Techo-Mark" "header" #f (typed "string" "minLength" 16 "maxLength" 16 "pattern" mark-pattern)
                   (text "A restore mark, exactly as an answer showed it. With `If-Match`: the mark from the answer you read that revision in. On a write that names no revision (a create, a link, a tag's rename or removal): the mark of your last sync. Before your first write, read once: `GET /v1/changes/latest` gives you a mark."
                         "A mark that is not the database's is a 412 restored: nothing is written."
                         (s+ "What a client does: " (see "The restore mark" "the-restore-mark") "."))
                   mark-example)))

  ;;; Headers on answers

  ;; header : String Boolean Json Json -> Json
  (define (header description required? schema example)
    (append (obj "description" description)
            (if required? (obj "required" #t) '())
            (obj "schema" schema "example" example)))

  (define mark-schema (typed "string" "minLength" 16 "maxLength" 16 "pattern" mark-pattern))
  (define echo-schema (typed "string" "minLength" 36 "maxLength" 36 "pattern" lower-uuid-pattern))

  (define headers
    (obj "WWW-Authenticate" (header "On every 401." #t (typed "string" "const" "Bearer") "Bearer")
         "Retry-After" (header "Seconds to wait before trying again." #t (typed "integer" "minimum" 0) 5)
         "ETag" (header "The node's revision, in quotes. Build If-Match from the JSON's `revision`, not from this."
                        #t (typed "string" "pattern" etag-pattern) "\"1\"")
         "ETagUnlessReplay" (header "The node's revision, in quotes. Not on a replay." #f
                                    (typed "string" "pattern" etag-pattern) "\"2\"")
         "Location" (header "The new node's path." #t (typed "string") (s+ "/v1/nodes/" id-1))
         "TechoMark" (header (s+ "The database's restore mark, read with the answer's data. Keep it with each revision you hold."
                                 " A Techo from before the mark sends none, and a proxy may strip it: an answer without it is"
                                 " not covered by the mark, not malformed.")
                             #t mark-schema mark-example)
         "TechoMarkIfRead" (header "The restore mark, when the 400 needed the node read first." #f
                                   mark-schema mark-example)
         "RequestIdEcho" (header "The request ID sent, back, when it was a good one: this server keeps the request ID's promises."
                                 #f echo-schema request-id-example)
         "Replayed" (header "On a replay: this request had landed before, and nothing was changed." #f
                            (typed "string" "const" "true") "true")
         "ReplayedAlways" (header "This request had landed before, and nothing was changed." #t
                                  (typed "string" "const" "true") "true")
         "NoStore" (header "Not to be kept by a cache." #t (typed "string" "const" "no-store") "no-store")
         "NoStoreOnReplay" (header "On a replay: not to be kept by a cache." #f
                                   (typed "string" "const" "no-store") "no-store")))

  ;;; Responses more than one operation gives

  (define responses
    (obj
     "Unauthorized"
     (problem "No key, a key in the wrong shape, an unknown key or a revoked one: all alike." '("unauthorized") (list www-h))
     "UnauthorizedEchoed"
     (problem "No key, a key in the wrong shape, an unknown key or a revoked one: all alike. Read nothing from an echo here."
              '("unauthorized") (list www-h echo-h))
     "BadRequest" (problem "A bad id or query." '("invalid_request"))
     "BadRequestEchoed" (problem "A bad id, header or path, or a header this route refuses." '("invalid_request") (list echo-h))
     "BadBody" (problem "The body is not JSON, or not the object this route takes. On a write that takes headers, a bad header too." '("invalid_json" "invalid_request"))
     "BadBodyEchoed"
     (problem "The body is not JSON, or not the object this route takes; or a bad id or header."
              '("invalid_json" "invalid_request") (list echo-h))
     "NotFound" (problem "No such node of yours: another account's and a deleted one look the same." '("not_found") (list mark-h))
     "NotFoundEchoed"
     (problem "No such node of yours: another account's and a deleted one look the same. For a kept copy's restore, also: no copy at that revision." '("not_found") (list mark-h echo-h))
     "KeyNotFound" (problem "No such key of yours: another account's looks the same." '("not_found"))
     "StaleEchoed"
     (problem (s+ "Nothing was written. `precondition_failed`: not at the revision you gave; read, merge, write again."
                  " `restored`: the mark you sent is not the database's; sync first, and do not merge yet. See "
                  (see "The restore mark" "the-restore-mark") ".")
              '("precondition_failed" "restored") (list mark-h echo-h))
     "Restored"
     (problem "The mark you sent is not the database's: it was restored from a backup. Sync again. Nothing was written."
              '("restored") (list mark-h))
     "RestoredEchoed"
     (problem "The mark you sent is not the database's: it was restored from a backup. Sync again. Nothing was written."
              '("restored") (list mark-h echo-h))
     "StateConflictEchoed"
     (problem "The node's state does not allow this; or the request ID is on another change."
              '("wrong_state" "request_id_reused") (list mark-h echo-h))
     "TaskConflictEchoed"
     (problem "In the trash, no Task, or a status the command cannot leave; or the request ID is on another change."
              '("wrong_state" "not_a_task" "wrong_status" "request_id_reused") (list mark-h echo-h))
     "TooLarge" (problem "The body is over 16 KiB." '("payload_too_large"))
     "TooLargeEchoed" (problem "The body is over 16 KiB." '("payload_too_large") (list echo-h))
     "NotJson" (problem "Content-Type is not application/json." '("unsupported_media_type"))
     "NotJsonEchoed" (problem "Content-Type is not application/json." '("unsupported_media_type") (list echo-h))
     "PreconditionRequired" (problem "No If-Match." '("precondition_required"))
     "PreconditionRequiredEchoed" (problem "No If-Match." '("precondition_required") (list echo-h))
     "Internal" (problem "Something broke. A write may or may not have happened." '("internal"))
     "Unavailable"
     (problem "Busy, stopping, or the database moved. Try again later." '("unavailable") (list retry-h))
     "Timeout" (problem "It took too long. A read was stopped; a write may still land." '("timeout"))))

  ;; server-errors : Json     the three a request can meet in the server, on every route with a key
  (define server-errors (obj "500" (rref "Internal") "503" (rref "Unavailable") "504" (rref "Timeout")))

  ;;; Operations

  ;; op : String String String String Json (Listof Json) (U Json #f) Json [Json] -> Json
  ;; An operation: ID, SUMMARY, DESCRIPTION, its one TAG, DOCS (an
  ;; externalDocs), PARAMETERS, BODY (#f for none), RESPONSES, and, when
  ;; given, its own SECURITY.
  (define (op id summary description tag docs parameters body responses . security)
    (append (obj "operationId" id "summary" summary)
            (if description (obj "description" description) '())
            (obj "tags" (arr tag))
            (if (null? security) '() (obj "security" (car security)))
            (obj "externalDocs" docs)
            (if (null? parameters) '() (obj "parameters" (list->vector parameters)))
            (if body (obj "requestBody" body) '())
            (obj "responses" responses)))

  ;; json-body : Json Json -> Json     a request body of SCHEMA, its named EXAMPLES
  (define (json-body schema examples)
    (obj "required" #t "content" (obj "application/json" (obj "schema" schema "examples" examples))))

  ;; example : String Json -> Json
  (define (example summary value) (obj "summary" summary "value" value))

  ;; The headers of a write that names a revision, of one that takes a request ID
  (define revision-write-params (list (pref "IfMatch") (pref "RequestId") (pref "Mark")))

  ;;; Health, login, the account and its keys

  (define get-health
    (op "getHealth" "Whether the server answers"
        (text "Needs no key, and opens no database: it says only that the server"
              "answers. `techo health` asks it. See [Check it](https://github.com/Kiyomi-Computation-Systems/techo/blob/main/docs/running.md#check-it).")
        "Health" (guide "the-api" "The guide: which routes need a key") '() #f
        (obj "200" (json-response "The server answers." (sref "Health") (obj "status" "ok")))
        (arr)))

  (define log-in
    (op "logIn" "Make a key from an email and a password"
        (text "An email and a password make a new API key. It is shown once, in `key`: keep it."
              "Every login makes a new key; an account may have 100 active ones."
              "A wrong email and a wrong password get the same answer, on purpose: do not try to tell them apart."
              "5 wrong tries for one email, or 20 tries of any kind from one address, in 15 minutes, and the next is a 429."
              "If the answer never arrives, a key may have been made: `GET /v1/keys` lists it under its name.")
        "Login" (guide "log-in" "The guide: Log in") '()
        (json-body (sref "LoginRequest")
                   (obj "login" (example "A login from a laptop"
                                         (obj "email" "ada@example.com" "password" "correct horse battery" "name" "laptop"))))
        (append
         (obj "201" (json-response "A new key, and its secret, shown this once."
                                   (sref "KeyWithSecret")
                                   (obj "id" "0193a5c0-8000-7000-8000-000000000001" "name" "laptop" "created" t0
                                        "last_used" 'null "revoked" 'null "key" secret-example)
                                   (list no-store-h))
              "400" (rref "BadBody")
              "401" (problem "The email or the password is wrong: the two look the same." '("invalid_credentials") (list www-h))
              "409" (problem "The password was right, but the account has 100 active keys. Revoke one first." '("too_many_keys"))
              "413" (rref "TooLarge")
              "415" (rref "NotJson")
              "429" (problem "Too many tries. Wait as Retry-After says, at most 900 seconds." '("rate_limited") (list retry-h)))
         server-errors)
        (arr)))

  (define get-account
    (op "getAccount" "Who the key belongs to" #f
        "Account" (guide "get-v1account" "The guide: GET /v1/account") '() #f
        (append
         (obj "200" (json-response "The key's account." (sref "Account")
                                   (obj "id" "0193a5c0-7b1e-7000-8000-0123456789ab" "username" "ada"
                                        "email" "ada@example.com" "created" t0))
              "401" (rref "Unauthorized"))
         server-errors)))

  (define list-keys
    (op "listKeys" "The account's keys"
        (text "The account's keys, in id order, paged. Never a secret."
              "`last_used` counts writes, not reads: a key that only reads shows null.")
        "Keys" (guide "get-v1keys" "The guide: GET /v1/keys") (list (pref "Limit") (pref "KeysAfter")) #f
        (append
         (obj "200" (json-response "A page of keys." (sref "KeyPage")
                                   (obj "items" (arr key-laptop key-phone) "next" "0193a5c0-8000-7000-8000-000000000002"))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized"))
         server-errors)))

  (define revoke-key
    (op "revokeKey" "Stop a key from working"
        (text "Stops a key of the account from working, any key, this one too. It takes no body."
              "Revoking a key twice answers the same; but a key that revoked itself gets a 401 on its second try."
              "Another account's key looks like no key: a 404.")
        "Keys" (guide "post-v1keysidrevoke" "The guide: POST /v1/keys/{id}/revoke") (list (pref "KeyId")) #f
        (append
         (obj "200" (json-response "The key, with `revoked` set." (sref "Key")
                                   (with (set-member key-phone "revoked" 1795602000000)))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (rref "KeyNotFound"))
         server-errors)))

  (define regenerate-key
    (op "regenerateKey" "Swap a key's secret for a new one"
        (text "Swaps the asking key's secret for a new one, shown once in `key`. The old secret stops working at once."
              "Only the key itself may do this: another key of the account gets a 403. It takes no body."
              "If the answer never arrives, try the old secret once: a 401 means that key is gone, so revoke it from another.")
        "Keys" (guide "post-v1keysidregenerate" "The guide: POST /v1/keys/{id}/regenerate") (list (pref "KeyId")) #f
        (append
         (obj "200" (json-response "The key and its new secret, shown this once."
                                   (sref "KeyWithSecret")
                                   (with key-laptop "key" secret-example)
                                   (list no-store-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "403" (problem "Another key of the account: a key can only regenerate itself." '("forbidden"))
              "404" (rref "KeyNotFound"))
         server-errors)))

  ;;; Nodes

  (define put-node
    (op "putNode" "Make a node, or replace its content"
        (text "One route, two writes; the header says which."
              ""
              "- `If-None-Match: *` makes the node: 201, the node, its ETag and Location. Add `parent` to make it in a Project or a Journal."
              "- `If-Match: \"N\"` replaces its content, if it is still at revision N: 200, the node and its new ETag."
              "  Send the whole content. Left out, `props` and `tags` are kept."
              ""
              "With neither header, it is a 428. A stale revision, or an id already used, is a 412 `precondition_failed`:"
              "read the node, merge, write again. Techo never merges."
              (s+ "A 412 `restored` is another matter: sync first, and do not merge yet. See " (see "The restore mark" "the-restore-mark") ".")
              "With a request ID, sending it again is safe: it is applied once, then replayed."
              ""
              "The restore mark: with `If-Match`, the one you read the revision with; on a create, the one of your last sync."
              "Before your first write, read once: `GET /v1/changes/latest` gives you a mark."
              ""
              "The props you may send are listed exactly, as this Techo judges them. A later Techo takes more members and"
              "more words: do not check what you send back against an older copy of this file.")
        "Nodes" (guide "put-v1nodesid-make-a-node" "The guide: make a node, and replace one")
        (list (pref "NodeId") (pref "IfNoneMatch") (pref "IfMatchToReplace") (pref "RequestId") (pref "Mark"))
        (json-body (obj "anyOf" (arr (sref "NodeCreate") (sref "NodeReplace")))
                   (obj "make" (example "Make a Note (If-None-Match: *)"
                                        (obj "kind" "note" "title" "Shopping" "body" "* apples" "content_type" "text/org"))
                        "makeTagged" (example "Make a Note with tags: they come back stored, errands and home-life"
                                              (obj "kind" "note" "title" "Shopping" "body" "* apples" "content_type" "text/org"
                                                   "tags" (arr "Errands" "Home Life")))
                        "makeNoteAt" (example "Make a Note about a time"
                                              (obj "kind" "note" "title" "Standup" "body" "" "content_type" "text/org"
                                                   "props" (obj "at" "2026-12-01T15:00")))
                        "makeFinishedTask" (example "Bring in a finished Task"
                                                    (obj "kind" "task" "title" "Call the bank" "body" "" "content_type" "text/org"
                                                         "props" task-props-example))
                        "makeContact" (example "Make a Contact"
                                               (obj "kind" "contact" "title" "Ada Lovelace" "body" "" "content_type" "text/org"
                                                    "props" contact-props-example))
                        "replace" (example "Replace its content (If-Match: \"1\")"
                                           (obj "title" "Shopping" "body" "* apples\n* pears" "content_type" "text/org"))))
        (append
         (obj "200" (replayable "Replaced: the node, whole." "Node" note-replaced-example #t
                                "A copy of a create that already landed is a replay too, and is answered here.")
              "201" (json-response "Made: the node, whole." (sref "Node") note-example
                                   (list etag-h location-h mark-h echo-h))
              "400" (problem "The body is not JSON, or not a node's content; a bad id or header; or props the node's kind does not take."
                             '("invalid_json" "invalid_request") (list mark-if-read-h echo-h))
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (problem "Another kind, in the trash, a parent that cannot hold it, a Task's status or closed changed; or the request ID is on another change."
                             '("kind_fixed" "wrong_state" "invalid_parent" "status_fixed" "request_id_reused")
                             (list mark-h echo-h))
              "412" (rref "StaleEchoed")
              "413" (problem "The body is over 1 MiB, or the request over 2 MiB; or the props over 4,096 bytes."
                             '("payload_too_large" "props_too_large") (list echo-h))
              "415" (rref "NotJsonEchoed")
              "428" (problem "Neither If-Match nor If-None-Match." '("precondition_required") (list echo-h)))
         server-errors)))

  (define get-node
    (op "getNode" "A node, whole" "The node, with its body and its ETag."
        "Nodes" (guide "get-v1nodesid" "The guide: GET /v1/nodes/{id}") (list (pref "NodeId")) #f
        (append
         (obj "200" (json-response "The node, whole." (sref "Node") note-example (list etag-h mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (rref "NotFound"))
         server-errors)))

  (define list-nodes
    (op "listNodes" "Your nodes, without their bodies"
        (text "Your nodes in one state, active unless you ask, in id order, without their bodies. Paged."
              "`parent` lists one node's children; without it the list is flat. `tag` lists the nodes that carry every tag named.")
        "Nodes" (guide "get-v1nodes" "The guide: GET /v1/nodes")
        (list (pref "State") (pref "Parent") (pref "TagFilter") (pref "Limit") (pref "NodesAfter")) #f
        (append
         (obj "200" (json-response "A page of nodes." (sref "NodePage")
                                   (obj "items" (arr (node-example id-1 "note" "active" 1 t0 #f '() "Shopping" (arr "errands")))
                                        "next" 'null)
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (problem "The `parent` named is no node of yours." '("not_found") (list mark-h)))
         server-errors)))

  ;;; Revisions

  (define list-revisions
    (op "listRevisions" "A node's kept copies"
        (text "Every copy of the node's content Techo kept, newest first, without bodies. Paged, by revision number."
              "The numbers can skip: a change of state, a move, and a rename or removal of a tag keep no copy.")
        "Revisions" (guide "get-v1nodesidrevisions" "The guide: GET /v1/nodes/{id}/revisions")
        (list (pref "NodeId") (pref "Limit") (pref "RevisionsAfter")) #f
        (append
         (obj "200" (json-response "A page of kept copies." (sref "RevisionPage")
                                   (obj "items" (arr (obj "revision" 2 "title" "Shopping" "content_type" "text/org" "props" '()
                                                          "created" 1795515300000)
                                                     (obj "revision" 1 "title" "Shopping" "content_type" "text/org" "props" '()
                                                          "created" t0))
                                        "next" 'null)
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (rref "NotFound"))
         server-errors)))

  (define get-revision
    (op "getRevision" "One kept copy, whole" "One old revision, whole, with its body and its tags."
        "Revisions" (guide "get-v1nodesidrevisionsn" "The guide: GET /v1/nodes/{id}/revisions/{n}")
        (list (pref "NodeId") (pref "RevisionNumber")) #f
        (append
         (obj "200" (json-response "The revision." (sref "Revision")
                                   (obj "revision" 1 "title" "Shopping" "body" "* apples" "content_type" "text/org"
                                        "props" '() "tags" (arr "errands") "created" t0)
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (problem "No such node of yours, or it kept no copy at that revision." '("not_found") (list mark-h)))
         server-errors)))

  (define restore-revision
    (op "restoreRevision" "Bring an old revision back as a new one"
        (text "Makes a new revision with revision n's title, body, content type, props and tags. Nothing old is changed."
              "A Task keeps its present status and closed. It does not move the node back. It takes no body.")
        "Revisions" (guide "post-v1nodesidrevisionsnrestore" "The guide: POST /v1/nodes/{id}/revisions/{n}/restore")
        (append (list (pref "NodeId") (pref "RevisionNumber")) revision-write-params) #f
        (append
         (obj "200" (replayable "Restored: the node, whole." "Node" note-replaced-example #t)
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (rref "StateConflictEchoed")
              "412" (rref "StaleEchoed")
              "428" (rref "PreconditionRequiredEchoed"))
         server-errors)))

  ;;; Putting a node away

  ;; state-change : String String String String String -> Json
  ;; POST /v1/nodes/{id}/WORD: archive, unarchive, trash or untrash. TO is
  ;; the description's words; STATE the state the example shows.
  (define (state-change id summary from to state)
    (op id summary
        (text (s+ "From " from " to " to ". It takes no body, and needs If-Match.")
              "The revision goes up by one. Any other move is a 409 wrong_state.")
        "Putting away" (guide "putting-a-node-away" "The guide: Putting a node away")
        (cons (pref "NodeId") revision-write-params) #f
        (append
         (obj "200" (replayable "The node without its body, and its new ETag." "NodeSummary"
                             (set-member note-trashed-example "state" state) #t)
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (rref "StateConflictEchoed")
              "412" (rref "StaleEchoed")
              "428" (rref "PreconditionRequiredEchoed"))
         server-errors)))

  (define delete-node
    (op "deleteNode" "Delete a trashed node, for good"
        (text "Removes a node in the trash, and every revision of it. It cannot be undone. It takes no body."
              "A node that still holds anything is a 409 has_children: empty it first."
              "Afterwards every route answers 404 for that id, and making a node with it is a 412.")
        "Putting away" (guide "putting-a-node-away" "The guide: Putting a node away")
        (cons (pref "NodeId") revision-write-params) #f
        (append
         (obj "200" (replay-only feed-item-purge-example)
              "204" (empty-response "Deleted." (list mark-h echo-h))
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (problem "Not in the trash, or it holds other nodes; or the request ID is on another change."
                             '("wrong_state" "has_children" "request_id_reused") (list mark-h echo-h))
              "412" (rref "StaleEchoed")
              "428" (rref "PreconditionRequiredEchoed"))
         server-errors)))

  ;;; Tasks

  ;; task-command : String String String String -> Json
  ;; POST /v1/nodes/{id}/WORD: done, wontdo or reopen.
  (define (task-command id summary from to)
    (op id summary
        (text (s+ "A Task from " from " to " to ". It takes no body, and needs If-Match.")
              "Each is a revision, with a copy. `closed` is set when a Task leaves TODO and removed by a reopen."
              "One that changes nothing is a 409 wrong_status; a node that is no Task, not_a_task; in the trash, wrong_state.")
        "Tasks" (guide "a-task" "The guide: A Task")
        (cons (pref "NodeId") revision-write-params) #f
        (append
         (obj "200" (replayable "The Task without its body, and its new ETag." "NodeSummary" (task-example to) #t)
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (rref "TaskConflictEchoed")
              "412" (rref "StaleEchoed")
              "428" (rref "PreconditionRequiredEchoed"))
         server-errors)))

  ;;; Folders

  (define move-node
    (op "moveNode" "Move a node to another parent"
        (text "Moves the node under another Project or Journal, or to the top level."
              "The revision goes up by one, even when the parent is the one it had. A move keeps no copy:"
              "restoring an old revision does not move a node back.")
        "Folders" (guide "folders" "The guide: Folders")
        (cons (pref "NodeId") revision-write-params)
        (json-body (sref "MoveRequest")
                   (obj "intoFolder" (example "Into a folder" (obj "parent" id-2))
                        "toTop" (example "To the top level" (obj "parent" 'null))))
        (append
         (obj "200" (replayable "The node without its body, and its new ETag." "NodeSummary" note-moved-example #t)
              "400" (rref "BadBodyEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (rref "NotFoundEchoed")
              "409" (problem "In the trash, a parent that cannot hold it, or a parent under it; or the request ID is on another change."
                             '("wrong_state" "invalid_parent" "would_loop" "request_id_reused") (list mark-h echo-h))
              "412" (rref "StaleEchoed")
              "413" (rref "TooLargeEchoed")
              "415" (rref "NotJsonEchoed")
              "428" (rref "PreconditionRequiredEchoed"))
         server-errors)))

  (define move-children
    (op "moveChildren" "Move a folder's children to another parent"
        (text "Moves the node's children to another parent, at most 1,000 a call: call it until `moved` is 0."
              "If-Match is the folder's revision, which does not change. Each child moved gets a new revision."
              "`left` counts what is still inside. Once `moved` is 0, those are trashed, or of a kind the new parent cannot hold."
              "It takes no request ID: one call changes many nodes, so Techo-Request-Id is a 400. Sending it twice is safe.")
        "Folders" (guide "deleting-a-folder" "The guide: Deleting a folder")
        (list (pref "NodeId") (pref "IfMatch") (pref "Mark"))
        (json-body (sref "MoveRequest") (obj "toTop" (example "To the top level" (obj "parent" 'null))))
        (append
         (obj "200" (json-response "How many moved, and how many are left." (sref "Moved") (obj "moved" 12 "left" 3)
                                   (list mark-h))
              "400" (rref "BadBody")
              "401" (rref "Unauthorized")
              "404" (problem "No such folder of yours: the one you name. A missing new parent is a 409." '("not_found") (list mark-h))
              "409" (problem "The new parent cannot hold children, is missing or in the trash, or is the folder or under it."
                             '("invalid_parent" "would_loop") (list mark-h))
              "412" (problem (s+ "Nothing was written. `precondition_failed`: not at the revision you gave; read, merge, write again."
                  " `restored`: the mark you sent is not the database's; sync first, and do not merge yet. See "
                  (see "The restore mark" "the-restore-mark") ".")
                             '("precondition_failed" "restored") (list mark-h))
              "413" (rref "TooLarge")
              "415" (rref "NotJson")
              "428" (rref "PreconditionRequired"))
         server-errors)))

  ;;; Links

  (define list-links
    (op "listLinks" "A node's links"
        (text "The node's links, out (what it points at) unless you ask for in, each with the node at the other end,"
              "without its body. By type, then the other node's id. Paged. Links to a trashed node are listed.")
        "Links" (guide "links" "The guide: Links")
        (list (pref "NodeId") (pref "Direction") (pref "LinkTypeFilter") (pref "Limit") (pref "LinksAfter")) #f
        (append
         (obj "200" (json-response "A page of links." (sref "LinkPage")
                                   (obj "items" (arr (obj "type" "mentions" "created" t0
                                                          "node" (node-example id-2 "contact" "active" 4 1795515220000 #f '()
                                                                               "Ada" (arr))))
                                        "next" 'null)
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (rref "NotFound"))
         server-errors)))

  (define link-example
    (obj "source" id-1 "type" "mentions" "target" id-2 "created" t0))

  (define put-link
    (op "putLink" "Make a link from one node to another"
        (text "Makes the link: 201. Already there: 200, with when it was first made. So sending it twice is safe."
              "No body and no If-Match: If-Match is a 400. Neither node's revision changes."
              "A 404 comes before a 409: either end no node of yours. No new link to or from a node in the trash.")
        "Links" (guide "links" "The guide: Links")
        (list (pref "NodeId") (pref "LinkType") (pref "LinkTarget") (pref "RequestId") (pref "Mark")) #f
        (append
         (obj "200" (json-response
                     "It was already there: the link, when it was first made. Or a replay: the feed's item, with `Techo-Replayed: true`."
                     (obj "oneOf" (arr (sref "Link") (sref "FeedItem")))
                     link-example
                     (list mark-h echo-h replayed-h no-store-on-replay-h))
              "201" (json-response "Made." (sref "Link") link-example (list mark-h echo-h))
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (problem "Either end is no node of yours." '("not_found") (list mark-h echo-h))
              "409" (rref "StateConflictEchoed")
              "412" (rref "RestoredEchoed"))
         server-errors)))

  (define delete-link
    (op "deleteLink" "Remove a link"
        (text "Removes the link: 204. A 404 means there is no such link, so after an answer that never"
              "arrived, a 404 on the second try means it is done.")
        "Links" (guide "links" "The guide: Links")
        (list (pref "NodeId") (pref "LinkType") (pref "LinkTarget") (pref "RequestId") (pref "Mark")) #f
        (append
         (obj "200" (replay-only feed-item-unlink-example)
              "204" (empty-response "Removed." (list mark-h echo-h))
              "400" (rref "BadRequestEchoed")
              "401" (rref "UnauthorizedEchoed")
              "404" (problem "No such link, or no such node of yours." '("not_found") (list mark-h echo-h))
              "409" (problem "The request ID is on another change." '("request_id_reused") (list mark-h echo-h))
              "412" (rref "RestoredEchoed"))
         server-errors)))

  ;;; Tags

  (define list-tags
    (op "listTags" "Your tags, each with how many nodes carry it"
        (text "Your tags, in order, each with its count, in every state. Paged: `after` and `next` are a tag,"
              "so percent-encode `next` when you send it back. A count of 1000 means 1,000 or more.")
        "Tags" (guide "get-v1tags" "The guide: GET /v1/tags") (list (pref "Limit") (pref "TagsAfter")) #f
        (append
         (obj "200" (json-response "A page of tags." (sref "TagPage")
                                   (obj "items" (arr (obj "tag" "errands" "count" 12) (obj "tag" "home-life" "count" 1000))
                                        "next" "home-life")
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized"))
         server-errors)))

  ;; tag-command : String String String String Json Json -> Json
  (define (tag-command id summary first body-name body-example answer-name answer-example)
    (op id summary
        (text first
              "Each call changes at most 500 nodes, in every state: call it again until `left` is 0."
              "Each node changed gets a new revision, but no copy. No If-Match: it names no one node,"
              "so If-Match or If-None-Match is a 400, and so is Techo-Request-Id. Sending it twice is safe.")
        "Tags" (guide "rename-or-remove-a-tag" "The guide: Rename or remove a tag")
        (list (pref "Mark"))
        (json-body (sref body-name) (obj "guide" (example "The guide's" body-example)))
        (append
         (obj "200" (json-response "One step: how many nodes it changed, and how many are left." (sref answer-name)
                                   answer-example (list mark-h))
              "400" (rref "BadBody")
              "401" (rref "Unauthorized")
              "412" (rref "Restored")
              "413" (rref "TooLarge")
              "415" (rref "NotJson"))
         server-errors)))

  (define rename-tag
    (tag-command "renameTag" "Rename a tag on every node"
                 "Renames a tag on every node that carries it. Onto a tag that exists, the two merge."
                 "RenameRequest" (obj "from" "home-life" "to" "home") "Renamed" (obj "renamed" 500 "left" 700)))

  (define remove-tag
    (tag-command "removeTag" "Remove a tag from every node"
                 "Takes a tag off every node that carries it."
                 "RemoveRequest" (obj "tag" "errands") "Removed" (obj "removed" 12 "left" 0)))

  (define normalise-tags
    (op "normaliseTags" "Ask what tags would be stored as"
        (text "For each word, what a write would store as a tag, or null when Techo refuses it. Nothing is stored."
              "Each word is answered alone, in the order sent. It ignores If-Match, If-None-Match, Techo-Request-Id"
              "and Techo-Mark, and shows no Techo-Mark: the answer is the same whatever the database holds."
              "A Techo from before this route answers 404 `not_found`.")
        "Tags" (guide "ask-what-a-tag-would-be-stored-as" "The guide: Ask what a tag would be stored as") '()
        (json-body (sref "NormaliseRequest")
                   (obj "guide" (example "The guide's" (obj "tags" (arr "Work" "\x65E5;\x672C;" "a\tb")))))
        (append
         (obj "200" (json-response "Each word's stored form, or null." (sref "Stored")
                                   (obj "stored" (arr "work" "\x65E5;\x672C;" 'null)))
              "400" (problem "The body is not JSON, or not exactly `tags`: a list of at most 50 strings."
                             '("invalid_json" "invalid_request"))
              "401" (rref "Unauthorized")
              "413" (rref "TooLarge")
              "415" (rref "NotJson"))
         server-errors)))

  ;;; Search

  (define search-nodes
    (op "searchNodes" "Find your nodes by their words"
        (text "Finds your nodes by their words: a title, the newest body, the tags, a Contact's words. Every word must be there."
              "Newest made first, without bodies, each with an excerpt of the body. Paged. The list's filters apply."
              "A search that passes 10 seconds is stopped: a 504.")
        "Search" (guide "search" "The guide: Search")
        (list (pref "SearchQ") (pref "SearchKind") (pref "State") (pref "Parent") (pref "TagFilter")
              (pref "Limit") (pref "NodesAfter"))
        #f
        (append
         (obj "200" (json-response "A page of the nodes found." (sref "SearchPage")
                                   (obj "items" (arr (with (node-example id-1 "note" "active" 2 1795515300000 #f '() "Shopping"
                                                                         (arr "errands"))
                                                           "excerpt" "* apples\n* green pears"))
                                        "next" 'null)
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "404" (problem "The `parent` named is no node of yours." '("not_found") (list mark-h)))
         server-errors)))

  ;;; Changes

  (define list-changes
    (op "listChanges" "What changed since a cursor"
        (text "Every change to your nodes after the cursor, oldest first, each with its node as it is now."
              "Pass the answer's `cursor` as the next `after`; it is never null. You are caught up when a page is empty,"
              "or its last seq reaches `latest.seq`. A 410 means the database was restored: start again."
              (s+ "How to keep a copy: " (see "Keeping a copy" "keeping-a-copy") "."))
        "Changes" (guide "changes" "The guide: Changes") (list (pref "ChangesAfter") (pref "Limit")) #f
        (append
         (obj "200" (json-response "A page of changes." (sref "ChangesPage")
                                   (obj "items" (arr feed-item-link-example feed-item-update-example)
                                        "cursor" changes-cursor
                                        "latest" (obj "seq" 18))
                                   (list mark-h))
              "400" (rref "BadRequest")
              "401" (rref "Unauthorized")
              "410" (problem "The cursor no longer fits: the database was restored, or the cursor is from an older Techo. Sync again from the start."
                             '("cursor_expired") (list mark-h)))
         server-errors)))

  (define latest-change
    (op "getLatestChange" "Where the feed ends now"
        "The cursor at your newest change, and its seq: 0 with no change yet. The first step of keeping a copy."
        "Changes" (guide "changes" "The guide: Changes") '() #f
        (append
         (obj "200" (json-response "Where the feed ends." (sref "Latest") (obj "cursor" changes-cursor "seq" 18)
                                   (list mark-h))
              "401" (rref "Unauthorized"))
         server-errors)))

  ;;; Requests

  (define get-request
    (op "getRequest" "What became of a request ID"
        (text "Asks, without writing, what became of a request ID: 200 and the feed's item for the change it made,"
              "or 404 unknown_request, \"not so far\": a copy still on its way can land later. Another account's ID"
              (s+ "is unknown too. Read " (see "Giving a request up" "giving-a-request-up")
                  " before you rely on an unknown_request."))
        "Requests" (guide "get-v1requestsid" "The guide: GET /v1/requests/{id}") (list (pref "RequestIdPath")) #f
        (append
         (obj "200" (json-response "The feed's item for the change this ID made." (sref "FeedItem")
                                   feed-item-update-example (list mark-h no-store-h))
              "400" (problem "Not a request ID: 36 characters, lower-case hex." '("invalid_request") (list no-store-h))
              "401" (problem "No key, a key in the wrong shape, an unknown key or a revoked one: all alike."
                             '("unauthorized") (list www-h no-store-h))
              "404" (problem (s+ "No change of yours carries this ID, so far. A plain `not_found` for a well-formed ID"
                                 " is a Techo from before request IDs.")
                             '("unknown_request") (list mark-h no-store-h)))
         server-errors)))

  ;;; The paths

  (define paths
    (obj "/health" (obj "get" get-health)
         "/v1/login" (obj "post" log-in)
         "/v1/account" (obj "get" get-account)
         "/v1/keys" (obj "get" list-keys)
         "/v1/keys/{id}/revoke" (obj "post" revoke-key)
         "/v1/keys/{id}/regenerate" (obj "post" regenerate-key)
         "/v1/nodes" (obj "get" list-nodes)
         "/v1/nodes/{id}" (obj "get" get-node "put" put-node "delete" delete-node)
         "/v1/nodes/{id}/revisions" (obj "get" list-revisions)
         "/v1/nodes/{id}/revisions/{n}" (obj "get" get-revision)
         "/v1/nodes/{id}/revisions/{n}/restore" (obj "post" restore-revision)
         "/v1/nodes/{id}/archive" (obj "post" (state-change "archiveNode" "Archive a node" "active" "archived" "archived"))
         "/v1/nodes/{id}/unarchive" (obj "post" (state-change "unarchiveNode" "Bring an archived node back" "archived" "active" "active"))
         "/v1/nodes/{id}/trash" (obj "post" (state-change "trashNode" "Put a node in the trash" "active or archived" "trashed" "trashed"))
         "/v1/nodes/{id}/untrash" (obj "post" (state-change "untrashNode" "Take a node out of the trash" "trashed"
                                                            "active, even if it was archived before" "active"))
         "/v1/nodes/{id}/done" (obj "post" (task-command "markTaskDone" "Mark a Task done" "TODO or WONTDO" "DONE"))
         "/v1/nodes/{id}/wontdo" (obj "post" (task-command "markTaskWontDo" "Mark a Task as won't do" "TODO or DONE" "WONTDO"))
         "/v1/nodes/{id}/reopen" (obj "post" (task-command "reopenTask" "Reopen a Task" "DONE or WONTDO" "TODO"))
         "/v1/nodes/{id}/move" (obj "post" move-node)
         "/v1/nodes/{id}/move-children" (obj "post" move-children)
         "/v1/nodes/{id}/links" (obj "get" list-links)
         "/v1/nodes/{id}/links/{type}/{target}" (obj "put" put-link "delete" delete-link)
         "/v1/tags" (obj "get" list-tags)
         "/v1/tags/rename" (obj "post" rename-tag)
         "/v1/tags/remove" (obj "post" remove-tag)
         "/v1/tags/normalise" (obj "post" normalise-tags)
         "/v1/search" (obj "get" search-nodes)
         "/v1/changes" (obj "get" list-changes)
         "/v1/changes/latest" (obj "get" latest-change)
         "/v1/requests/{id}" (obj "get" get-request)))

  ;;; The document's head

  (define description
    (text "Techo keeps notes, tasks and contacts, as nodes, behind a JSON API."
          ""
          "This file is for tools: client generators, API browsers, mock servers."
          "The guide is the contract. It says how a client should behave, which a"
          "schema cannot: where the two differ, the guide wins and this file has a"
          "bug. Each operation links its section of the guide."
          ""
          "Every route but `GET /health` is under `/v1`. Each needs an API key but"
          "`POST /v1/login`, which makes one, and `GET /health`."
          "A time is whole milliseconds since 1970, UTC."))

  (define info
    (obj "title" "Techo API"
         "version" techo-version
         "description" description
         "license" (obj "name" "BSD-3-Clause" "identifier" "BSD-3-Clause")))

  (define servers
    (arr (obj "url" "http://127.0.0.1:8080"
              "description" "An example: replace it with your server's address.")))

  (define tags
    (arr (obj "name" "Login" "description" "An email and a password make an API key.")
         (obj "name" "Account" "description" "Who a key belongs to.")
         (obj "name" "Keys" "description" "The account's keys: list, revoke, regenerate.")
         (obj "name" "Nodes" "description" "Make, replace, read and list nodes.")
         (obj "name" "Revisions" "description" "A node's kept copies, and bringing one back.")
         (obj "name" "Putting away" "description" "Archive, trash and untrash a node, and delete one for good.")
         (obj "name" "Tasks" "description" "A Task's status, changed by a command.")
         (obj "name" "Folders" "description" "Moving nodes into Projects and Journals, and out.")
         (obj "name" "Links" "description" "One node pointing at another.")
         (obj "name" "Tags" "description" "Short labels on nodes.")
         (obj "name" "Search" "description" "Finding nodes by their words.")
         (obj "name" "Changes" "description" "The feed of every change, for keeping a copy.")
         (obj "name" "Requests" "description" "What became of a write's request ID.")
         (obj "name" "Health" "description" "Whether the server answers.")))

  (define security-schemes
    (obj "bearer"
         (obj "type" "http"
              "scheme" "bearer"
              "bearerFormat" "techo_ and 64 lower-case hex digits"
              "description"
              (text "An API key, sent as `Authorization: Bearer techo_...`. A login makes"
                    "one, and shows it once. No header, a key in the wrong shape, an"
                    "unknown key and a revoked key all get the same 401."))))

  (define components
    (obj "securitySchemes" security-schemes
         "parameters" parameters
         "headers" headers
         "schemas" schemas
         "responses" responses))

  ;; openapi-document : Json
  ;; The whole OpenAPI 3.1.0 document, its members in the printed order.
  (define openapi-document
    (obj "openapi" "3.1.0"
         "info" info
         "servers" servers
         "externalDocs" (obj "description" "The guide: the contract" "url" guide-url)
         "tags" tags
         "security" (arr (obj "bearer" (arr)))
         "paths" paths
         "components" components))

  (define http-methods '("get" "put" "post" "delete" "options" "head" "patch" "trace"))

  ;; openapi-routes : (Listof (Pair Symbol String))
  ;; Each operation of the document as (METHOD . "/path/{param}"), METHOD
  ;; upper case, in the document's order.
  (define openapi-routes
    (apply append
           (map (lambda (p)
                  (map (lambda (m) (cons (string->symbol (string-upcase (car m))) (car p)))
                       (filter (lambda (m) (member (car m) http-methods)) (cdr p))))
                paths)))
)
