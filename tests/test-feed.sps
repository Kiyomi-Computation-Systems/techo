#!r6rs
;;; The feed suite: slice 8's (techo feed). All pure.
;;;
;;;   the cursor    its text both ways, each malformed form refused
;;;   the digest    known answers (FNV-1a, computed apart with python3), each
;;;                 input changing it, NULL against empty, lengths, the 254 limit
;;;   the verdict   every case, boundaries too
;;;   the item      its JSON members, in order
;;;   the rules     no export is a name (rnrs) or (chezscheme) exports
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) library-exports make-list)
        (techo-testing)
        (techo feed))

(define runner (test-runner-simple))
(test-runner-current runner)
(test-begin "feed")

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define two63 (expt 2 63))
(define two64 (expt 2 64))

;; zeros : Natural -> String
(define (zeros n) (make-string n #\0))

;; parse : Any -> (U (List Natural Natural Natural Natural) 'old #f (List 'raised String))
(define (parse s) (attempt (lambda () (parse-cursor s))))

;;; The cursor's text

;; The cursor is four 16-digit parts: resume, newest, digest, mark. 'old is
;; a slice 8 cursor (48 digits) that slice 8's parser accepted.

(define z48 (zeros 48))
(define z64 (zeros 64))

(test-equal "zero-cursor: 64 zeros for mark 0" z64 (attempt (lambda () (zero-cursor 0))))
(test-equal "zero-cursor: the mark in the last part"
  (string-append (zeros 48) "000000000000002a")
  (attempt (lambda () (zero-cursor 42))))
(test-equal "make-cursor: all zero is the zero cursor" z64
  (attempt (lambda () (make-cursor 0 0 0 0))))
(test-equal "make-cursor: 16 digits each, in order, lower case"
  (string-append "0000000000000020" "0000000000000abc" "00000000000000ff" "0000000000000123")
  (attempt (lambda () (make-cursor 32 #xabc #xff #x123))))
(test-equal "make-cursor: a 64-bit digest and mark fill their 16"
  "0000000000000001000000000000000affffffffffffffffffffffffffffffff"
  (attempt (lambda () (make-cursor 1 10 (- two64 1) (- two64 1)))))
(test-equal "make-cursor: the longest cursor is within the guide's bound of 255 characters"
  #t
  (guard (e (#t 'raised))
    (<= (string-length (make-cursor (- two64 1) (- two64 1) (- two64 1) (- two64 1))) 255)))
(test-equal "make-cursor: a part of 2^64 is an assertion violation" 'violation
  (guard (e ((assertion-violation? e) 'violation) (#t 'other))
    (make-cursor 0 0 0 two64)
    'no-raise))
(test-equal "make-cursor: a resume of 2^64 is an assertion violation" 'violation
  (guard (e ((assertion-violation? e) 'violation) (#t 'other))
    (make-cursor two64 0 0 0)
    'no-raise))
(test-equal "parse-cursor: the zero cursor" '(0 0 0 0) (parse z64))
(test-equal "parse-cursor: zero-cursor's text" '(0 0 0 9) (parse (zero-cursor 9)))
(test-equal "round trip: ordinary" '(5 32 123456789 77)
  (parse (make-cursor 5 32 123456789 77)))
(test-equal "round trip: 2^63-1 in resume, newest and mark" (list (- two63 1) (- two63 1) (- two64 1) (- two63 1))
  (parse (make-cursor (- two63 1) (- two63 1) (- two64 1) (- two63 1))))
(test-equal "round trip: resume equal to newest" '(7 7 0 1) (parse (make-cursor 7 7 0 1)))
(test-equal "round trip: a mark of 0 parses" '(7 7 0 0) (parse (make-cursor 7 7 0 0)))
(test-equal "parse-cursor: lower case a-f read" '(10 #xabcdef 0 #xfe)
  (parse "000000000000000a0000000000abcdef000000000000000000000000000000fe"))

(test-equal "refused: 47 characters" #f (parse (zeros 47)))
(test-equal "refused: 49 characters" #f (parse (zeros 49)))
(test-equal "refused: 63 characters" #f (parse (zeros 63)))
(test-equal "refused: 65 characters" #f (parse (zeros 65)))
(test-equal "refused: 80 characters" #f (parse (zeros 80)))
(test-equal "refused: the empty string" #f (parse ""))
(test-equal "refused: upper case" #f
  (parse "000000000000000A0000000000ABCDEF00000000000000000000000000000000"))
(test-equal "refused: upper case in the mark" #f
  (parse (string-append (zeros 48) "000000000000000A")))
(test-equal "refused: a minus" #f (parse (string-append "-" (zeros 63))))
(test-equal "refused: a minus inside a part" #f
  (parse (string-append (zeros 16) "-" (zeros 47))))
(test-equal "refused: a minus in the mark" #f
  (parse (string-append (zeros 48) "-" (zeros 15))))
(test-equal "refused: a plus" #f (parse (string-append "+" (zeros 63))))
(test-equal "refused: #x" #f (parse (string-append "#x" (zeros 62))))
(test-equal "refused: #e" #f (parse (string-append "#e" (zeros 62))))
(test-equal "refused: a slash" #f (parse (string-append "1/2" (zeros 61))))
(test-equal "refused: an at sign" #f (parse (string-append "1@2" (zeros 61))))
(test-equal "refused: a space" #f (parse (string-append " " (zeros 63))))
(test-equal "refused: a trailing space" #f (parse (string-append (zeros 63) " ")))
(test-equal "refused: a non-ASCII character" #f
  (parse (string-append (zeros 63) (string (integer->char #x663)))))
(test-equal "refused: g, past f" #f (parse (string-append (zeros 63) "g")))
(test-equal "refused: a first part of 2^63" #f
  (parse (string-append "8000000000000000" (zeros 48))))
(test-equal "refused: a second part of 2^63" #f
  (parse (string-append (zeros 16) "8000000000000000" (zeros 32))))
(test-equal "refused: a first part of 2^64-1" #f
  (parse (string-append "ffffffffffffffff" "ffffffffffffffff" (zeros 32))))
(test-equal "refused: a mark of 2^63" #f
  (parse (string-append (zeros 48) "8000000000000000")))
(test-equal "refused: a mark of 2^64-1" #f
  (parse (string-append (zeros 48) "ffffffffffffffff")))
(test-equal "parse-cursor: a mark of 2^63-1 is read" (list 0 0 0 (- two63 1))
  (parse (string-append (zeros 48) "7fffffffffffffff")))
(test-equal "refused: resume above newest" #f (parse (make-cursor 6 5 0 0)))
(test-equal "refused: resume above newest, by one at the top" #f
  (parse (make-cursor (- two63 1) (- two63 2) 0 0)))
(test-equal "refused: not a string" #f (parse 'abc))
(test-equal "refused: a number" #f (parse 0))
(test-equal "refused: a list" #f (parse '(0 0 0 0)))
(test-equal "refused: a bytevector" #f (parse (make-bytevector 64 48)))
(test-equal "refused: false" #f (parse #f))

;; the old (slice 8) text, 48 digits
(test-equal "old: the slice 8 zero cursor" 'old (parse z48))
(test-equal "old: an ordinary slice 8 cursor" 'old
  (parse "000000000000000500000000000000200000000000ab1234"))
(test-equal "old: resume equal to newest" 'old
  (parse "000000000000000700000000000000070000000000000000"))
(test-equal "old: the top parts, 2^63-1" 'old
  (parse "7fffffffffffffff7fffffffffffffffffffffffffffffff"))
(test-equal "old: a digest of 2^64-1 is accepted by slice 8" 'old
  (parse (string-append (zeros 16) "0000000000000001" "ffffffffffffffff")))
(test-equal "not old: upper case" #f
  (parse "000000000000000A0000000000ABCDEF0000000000000000"))
(test-equal "not old: a non-hex character" #f
  (parse (string-append (zeros 47) "g")))
(test-equal "not old: a non-hex character in the first part" #f
  (parse (string-append "000000000000000x" (zeros 32))))
(test-equal "not old: resume above newest" #f
  (parse (string-append "0000000000000006" "0000000000000005" (zeros 16))))
(test-equal "not old: a first part of 2^63" #f
  (parse (string-append "8000000000000000" (zeros 32))))
(test-equal "not old: a second part of 2^63" #f
  (parse (string-append (zeros 16) "8000000000000000" (zeros 16))))
(test-equal "not old: a minus" #f (parse (string-append "-" (zeros 47))))
(test-equal "not old: #x" #f (parse (string-append "#x" (zeros 46))))
(test-equal "not old: a slash" #f (parse (string-append "1/2" (zeros 45))))
(test-equal "not old: a space" #f (parse (string-append " " (zeros 47))))

;;; The digest
;;;
;;; Known answers computed apart: a python3 script on the host, FNV-1a 64
;;; (offset basis 14695981039346656037, prime 1099511628211), over the bytes
;;; seq (8, big-endian), created (8), node (16), revision (8), then op, type
;;; and target each as 255 when #f, else a length byte and the bytes.

(define node-a (make-bytevector 16 0))
(define node-b (u8-list->bytevector '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)))
(define node-b-rev (u8-list->bytevector '(16 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1)))
(define node-ff (make-bytevector 16 255))
(define tgt-iota (u8-list->bytevector '(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15)))

;; digest : Any ... -> (U Natural (List 'raised String))
;; row-digest of ARGS, a row's seven fields, and #f for its request ID: a
;; row without one. The 7-argument form is gone (slice 10, task 4); the
;; answers recorded for it hold for a row given #f.
(define (digest . args) (attempt (lambda () (apply row-digest (append args '(#f))))))

;; digest-of : Any ... -> (U Natural (List 'raised String))
;; row-digest of ARGS as given, the request ID last.
(define (digest-of . args) (attempt (lambda () (apply row-digest args))))

;; digest-violation : Any ... -> (U 'violation 'other (List Natural))
;; As digest, a row's seven fields and #f.
(define (digest-violation . args)
  (guard (e ((assertion-violation? e) 'violation) (#t 'other))
    (list (apply row-digest (append args '(#f))))))

;; digest-violation-of : as digest-violation, ARGS as given
(define (digest-violation-of . args)
  (guard (e ((assertion-violation? e) 'violation) (#t 'other))
    (list (apply row-digest args))))

(test-equal "digest: all zero, empty op, no type, no target" 9454952789660952461
  (digest 0 0 node-a 0 "" #f #f))
(test-equal "digest: a create, no type, no target" 17249916636322232439
  (digest 1 2 node-b 3 "create" #f #f))
(test-equal "digest: a link, a type and a target" 17925287086591142023
  (digest 1 2 node-b 3 "link" "blocks" tgt-iota))
(test-equal "digest: a real-sized row" 2683448838077784757
  (digest 32 1700000000000 node-b 7 "update" #f #f))
(test-equal "digest: the top of every field, non-ASCII op, type, 0xff target" 2933849839230913415
  (digest (- two63 1) (- two64 1) node-ff (- two64 1) "\xe9;" "\xe9;" node-ff))
(test-assert "digest: always a 64-bit natural"
  (let ((d (digest 1 2 node-b 3 "create" #f #f)))
    (and (integer? d) (exact? d) (<= 0 d) (< d two64))))
(test-equal "digest: seq changes it" 13449029599870850128 (digest 2 2 node-b 3 "create" #f #f))
(test-equal "digest: created changes it" 8486941670348203710 (digest 1 3 node-b 3 "create" #f #f))
(test-equal "digest: node changes it" 9708330584089800855 (digest 1 2 node-b-rev 3 "create" #f #f))
(test-equal "digest: revision changes it" 12039328615273777500 (digest 1 2 node-b 4 "create" #f #f))
(test-equal "digest: op changes it" 17956124521813566014 (digest 1 2 node-b 3 "update" #f #f))
(test-equal "digest: a type changes it" 8301332519223197366
  (digest 1 2 node-b 3 "link" "blocks" #f))
(test-equal "digest: a target changes it" 12172478350579884423
  (digest 1 2 node-b 3 "link" "blocks" node-a))
(test-equal "digest: an empty type" 7047380340228253198 (digest 1 2 node-b 3 "link" "" #f))
(test-equal "digest: a NULL type" 7216828276241614005 (digest 1 2 node-b 3 "link" #f #f))
(test-assert "digest: an empty type differs from a NULL type"
  (not (equal? (digest 1 2 node-b 3 "link" "" #f) (digest 1 2 node-b 3 "link" #f #f))))
(test-equal "digest: an empty target" 9745280690178600826 (digest 1 2 node-b 3 "link" "x" (make-bytevector 0)))
(test-equal "digest: a NULL target" 9745213619969279955 (digest 1 2 node-b 3 "link" "x" #f))
(test-assert "digest: an empty target differs from a NULL target"
  (not (equal? (digest 1 2 node-b 3 "link" "x" (make-bytevector 0))
               (digest 1 2 node-b 3 "link" "x" #f))))
(test-equal "digest: op ab, type c" 2392685118179367483 (digest 1 2 node-b 3 "ab" "c" #f))
(test-equal "digest: op a, type bc" 17690709652879990921 (digest 1 2 node-b 3 "a" "bc" #f))
(test-equal "digest: a 254-byte type" 16209891272492622716
  (digest 1 2 node-b 3 "link" (make-string 254 #\t) #f))
(test-equal "digest: a 254-byte target" 12948270898004067962
  (digest 1 2 node-b 3 "link" "x" (make-bytevector 254 7)))
(test-equal "digest: a 255-byte type is an assertion violation" 'violation
  (digest-violation 1 2 node-b 3 "link" (make-string 255 #\t) #f))
(test-equal "digest: a 255-byte target is an assertion violation" 'violation
  (digest-violation 1 2 node-b 3 "link" "x" (make-bytevector 255 7)))
(test-equal "digest: a 255-byte op is an assertion violation" 'violation
  (digest-violation 1 2 node-b 3 (make-string 255 #\o) #f #f))
(test-equal "digest: a type of 127 two-byte characters is 254 bytes, not a violation" 'ok
  (let ((r (digest-violation 1 2 node-b 3 "link" (make-string 127 #\xe9) #f)))
    (if (and (pair? r) (integer? (car r))) 'ok r)))
(test-equal "digest: a type of 128 two-byte characters is 256 bytes, a violation" 'violation
  (digest-violation 1 2 node-b 3 "link" (make-string 128 #\xe9) #f))

;;; The digest and a request ID (slice 10)
;;;
;;; A row's ID is one more field, the last, only when the row has one: a
;;; row without, given #f, digests as above, so no cursor made before
;;; migration 11 expires. Known answers by the same python3 script, the
;;; ID appended as a field (16, then its bytes).

(define req-a (make-bytevector 16 #x5f))

(test-equal "digest: a row without an ID, given #f, keeps every recorded answer: a create, a link, all zero, the top of every field"
  (list 17249916636322232439 17925287086591142023 9454952789660952461 2933849839230913415)
  (list (digest-of 1 2 node-b 3 "create" #f #f #f)
        (digest-of 1 2 node-b 3 "link" "blocks" tgt-iota #f)
        (digest-of 0 0 node-a 0 "" #f #f #f)
        (digest-of (- two63 1) (- two64 1) node-ff (- two64 1) "\xe9;" "\xe9;" node-ff #f)))
(test-equal "digest: a create with an ID" 11735303056918536501
  (digest-of 1 2 node-b 3 "create" #f #f req-a))
(test-equal "digest: the same create with another ID" 17378734592569869141
  (digest-of 1 2 node-b 3 "create" #f #f tgt-iota))
(test-equal "digest: a link with an ID" 13923055276776863621
  (digest-of 1 2 node-b 3 "link" "blocks" tgt-iota req-a))
(test-assert "digest: a row with an ID differs from the same row without, and from it with another ID"
  (let ((with-a (digest-of 1 2 node-b 3 "create" #f #f req-a))
        (with-b (digest-of 1 2 node-b 3 "create" #f #f tgt-iota))
        (without (digest-of 1 2 node-b 3 "create" #f #f #f)))
    (and (integer? with-a) (integer? with-b) (integer? without)
         (not (= with-a without)) (not (= with-b without)) (not (= with-a with-b)))))
(test-equal "digest: an ID of 255 bytes is an assertion violation, as any field" 'violation
  (digest-violation-of 1 2 node-b 3 "create" #f #f (make-bytevector 255 7)))

;;; The verdict

;; verdict : (List Natural Natural Natural Natural) Natural (U Natural #f) Natural
;;           -> Symbol
(define (verdict c present d mark) (attempt (lambda () (cursor-verdict c present d mark))))

(test-equal "verdict: the zero cursor on an empty account" 'page (verdict '(0 0 0 5) 0 #f 5))
(test-equal "verdict: the zero cursor on an account with rows" 'page (verdict '(0 0 0 5) 9 42 5))
(test-equal "verdict: newest 0 with a digest expires" 'expired (verdict '(0 0 1 5) 0 #f 5))
(test-equal "verdict: newest 0 with a digest expires, rows present" 'expired (verdict '(0 0 1 5) 9 42 5))
(test-equal "verdict: newest 0 with a resume expires" 'expired (verdict '(1 0 0 5) 9 42 5))
(test-equal "verdict: cursor ahead of the account" 'expired (verdict '(3 6 77 5) 5 77 5))
(test-equal "verdict: cursor ahead by one" 'expired (verdict '(3 6 77 5) 5 #f 5))
(test-equal "verdict: cursor at the present newest, digest equal" 'page (verdict '(3 5 77 5) 5 77 5))
(test-equal "verdict: cursor below the newest, digest equal" 'page (verdict '(3 4 77 5) 5 77 5))
(test-equal "verdict: cursor at 1, digest equal" 'page (verdict '(0 1 77 5) 5 77 5))
(test-equal "verdict: no row at the cursor's newest" 'expired (verdict '(3 4 77 5) 5 #f 5))
(test-equal "verdict: the digest differs" 'expired (verdict '(3 4 77 5) 5 78 5))
(test-equal "verdict: the digest differs by the top bit" 'expired
  (verdict (list 3 4 (- two64 1) 5) 5 (- (- two64 1) two63) 5))
(test-equal "verdict: a digest of 0 is a digest, not a missing row" 'page (verdict '(1 4 0 5) 5 0 5))
(test-equal "verdict: a digest of 0 against a row that differs" 'expired (verdict '(1 4 0 5) 5 1 5))
(test-equal "verdict: a huge present newest" 'page
  (verdict (list 0 (- two63 1) 5 5) (- two63 1) 5 5))
(test-equal "verdict: a mark of 0 on both sides is a match" 'page (verdict '(3 5 77 0) 5 77 0))

;; a wrong mark expires in every case that is otherwise 'page
(test-equal "verdict: wrong mark, the zero cursor on an empty account" 'expired
  (verdict '(0 0 0 5) 0 #f 6))
(test-equal "verdict: wrong mark, the zero cursor with rows" 'expired
  (verdict '(0 0 0 5) 9 42 6))
(test-equal "verdict: wrong mark, the zero cursor of mark 0" 'expired
  (verdict '(0 0 0 0) 9 42 6))
(test-equal "verdict: wrong mark, the file's mark is 0" 'expired
  (verdict '(0 0 0 5) 9 42 0))
(test-equal "verdict: wrong mark, cursor at the present newest, digest equal" 'expired
  (verdict '(3 5 77 5) 5 77 6))
(test-equal "verdict: wrong mark, cursor below the newest, digest equal" 'expired
  (verdict '(3 4 77 5) 5 77 4))
(test-equal "verdict: wrong mark, a digest of 0" 'expired (verdict '(1 4 0 5) 5 0 6))
(test-equal "verdict: wrong mark, a huge present newest" 'expired
  (verdict (list 0 (- two63 1) 5 5) (- two63 1) 5 (- two63 1)))
(test-equal "verdict: wrong mark, a mark differing in the top bit only" 'expired
  (verdict (list 3 4 77 (- two63 1)) 5 77 0))

;;; The item

;; item : Any ... -> Alist
(define (item . args) (attempt (lambda () (apply change-item args))))

(define node-json '(("id" . "n1") ("title" . "T")))

(test-equal "item: a link with no request and a null node"
  '(("seq" . 9) ("op" . "link") ("id" . "abc") ("revision" . 1) ("created" . 1704)
    ("link" . (("type" . "refs") ("target" . "zzz"))) ("request" . null) ("node" . null))
  (item 9 "link" "abc" 1 1704 '("refs" . "zzz") 'null #f))

;; Slice 10: an item given the request has the member `request`, the ID's
;; text as handed in or null, after the link and before the node: the
;; row's own columns in the row's order, then the node.

(define rq "5f0c0000-0000-4000-8000-000000000001")

(test-equal "item: a plain item with its request"
  `(("seq" . 5) ("op" . "update") ("id" . "abc") ("revision" . 3) ("created" . 1700)
    ("request" . ,rq) ("node" . ,node-json))
  (item 5 "update" "abc" 3 1700 'none node-json rq))
(test-equal "item: a plain item whose write carried no request: null"
  `(("seq" . 5) ("op" . "update") ("id" . "abc") ("revision" . 3) ("created" . 1700)
    ("request" . null) ("node" . ,node-json))
  (item 5 "update" "abc" 3 1700 'none node-json #f))
(test-equal "item: a link item with its request, after the link"
  `(("seq" . 6) ("op" . "link") ("id" . "abc") ("revision" . 1) ("created" . 1701)
    ("link" . (("type" . "blocks") ("target" . "def"))) ("request" . ,rq)
    ("node" . ,node-json))
  (item 6 "link" "abc" 1 1701 '("blocks" . "def") node-json rq))
(test-equal "item: an unknown link, no request"
  `(("seq" . 7) ("op" . "unlink") ("id" . "abc") ("revision" . 2) ("created" . 1702)
    ("link" . null) ("request" . null) ("node" . ,node-json))
  (item 7 "unlink" "abc" 2 1702 'unknown node-json #f))
(test-equal "item: a purge's item with its request and a null node"
  `(("seq" . 8) ("op" . "purge") ("id" . "abc") ("revision" . 4) ("created" . 1703)
    ("request" . ,rq) ("node" . null))
  (item 8 "purge" "abc" 4 1703 'none 'null rq))

;;; The restore mark's text (slice 11): parse-mark and mark->string

;; mark-of : Any -> (U Natural 'invalid (List 'raised String))
(define (mark-of x) (attempt (lambda () (parse-mark x))))

(test-equal "mark: 16 lower-case hex digits worth 1 to 2^63 - 1 are that number"
  (list 1 (- two63 1) #xdeadbeef #x0123456789abcdef #x7000000000000000)
  (map mark-of '("0000000000000001" "7fffffffffffffff" "00000000deadbeef" "0123456789abcdef"
                 "7000000000000000")))

(test-equal "mark: refused, each 'invalid: 15 and 17 digits, upper case, one capital, a g, the empty string, 16 zeros, 2^63, 2^63 + 1, 2^64 - 1"
  (make-list 10 'invalid)
  (map mark-of '("000000000000001" "00000000000000001" "00000000DEADBEEF" "00000000deadbeeF"
                 "000000000000000g" "" "0000000000000000" "8000000000000000" "8000000000000001"
                 "ffffffffffffffff")))

(test-equal "mark: refused, each 'invalid: what string->number in radix 16 would take (#x, a sign, a fraction, an exponent marker), and white space around or inside: the server trims a field before any handler, so the parser trims nothing"
  (make-list 8 'invalid)
  (map mark-of '("#x00000000000001" "+000000000000001" "-000000000000001" "0000000000000/01"
                 " 000000000000001" "000000000000001 " "\t000000000000001" "00000000 0000001")))

(test-equal "mark: what is no string is 'invalid, never a raise: a number, #f, a list of the text, a symbol, a bytevector"
  (make-list 5 'invalid)
  (map mark-of (list 1 #f (list "0000000000000001") 'm (make-bytevector 16 48))))

(test-equal "mark->string: 16 lower-case digits, zero-padded"
  '("0000000000000001" "7fffffffffffffff" "0000000000abcdef" "0123456789abcdef")
  (attempt (lambda () (map mark->string (list 1 (- two63 1) #xabcdef #x0123456789abcdef)))))

;; mark->string-raised : Any -> (U 'violation 'answered 'other)
(define (mark->string-raised x)
  (guard (e ((and (assertion-violation? e) (who-condition? e) (eq? (condition-who e) 'mark->string)) 'violation)
            (#t 'other))
    (mark->string x)
    'answered))

(test-equal "mark->string: 0, 2^63, 2^64, -1, 1.0, 3/2 and a string are no mark: an assertion violation, who mark->string"
  (make-list 7 'violation)
  (map mark->string-raised (list 0 two63 two64 -1 1.0 3/2 "1")))

(test-equal "mark: round trip, parse-mark of mark->string is the mark, at both ends and between"
  (list 1 2 15 16 255 #xdeadbeef (- two63 2) (- two63 1) 6004799503160661)
  (attempt (lambda ()
             (map (lambda (m) (parse-mark (mark->string m)))
                  (list 1 2 15 16 255 #xdeadbeef (- two63 2) (- two63 1) 6004799503160661)))))

(test-equal "mark: round trip, mark->string of parse-mark is the text"
  '("0000000000000001" "7fffffffffffffff" "00000000deadbeef")
  (attempt (lambda () (map (lambda (t) (mark->string (parse-mark t)))
                           '("0000000000000001" "7fffffffffffffff" "00000000deadbeef")))))

(test-equal "mark: a cursor's last 16 digits are mark->string of its mark, zero-cursor's too"
  (list #t #t #t #t)
  (attempt (lambda ()
             (map (lambda (m)
                    (and (string=? (substring (make-cursor 5 9 #xffffffffffffffff m) 48 64) (mark->string m))
                         (string=? (substring (zero-cursor m) 48 64) (mark->string m))))
                  (list 1 #xdeadbeef (- two63 1) 6004799503160661)))))

(test-equal "mark: a cursor's mark, as parse-cursor reads it, is parse-mark of its last 16 digits"
  (list #xdeadbeef (- two63 1))
  (attempt (lambda ()
             (map (lambda (m) (let ((c (make-cursor 3 4 5 m)))
                                (and (equal? (cadddr (parse-cursor c)) (parse-mark (substring c 48 64)))
                                     (parse-mark (substring c 48 64)))))
                  (list #xdeadbeef (- two63 1))))))

;;; The rules

(test-equal "row-digest and change-item: the 7-argument forms are gone (slice 10, task 4): each raises"
  '(raised raised)
  (list (guard (e (#t 'raised)) (row-digest 1 2 node-b 3 "create" #f #f) 'answered)
        (guard (e (#t 'raised)) (change-item 5 "update" "abc" 3 1700 'none node-json) 'answered)))

(test-equal "no export is a name (rnrs) or (chezscheme) exports"
  '()
  (attempt (lambda ()
             (let ((taken (append (library-exports '(rnrs)) (library-exports '(chezscheme)))))
               (filter (lambda (name) (memq name taken)) (library-exports '(techo feed)))))))

(test-equal "names: exactly the pinned interface"
  '(change-item cursor-verdict make-cursor mark->string parse-cursor parse-mark row-digest zero-cursor)
  (attempt (lambda ()
             (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                        (library-exports '(techo feed))))))

(test-end "feed")

(exit (suite-exit-status runner))
