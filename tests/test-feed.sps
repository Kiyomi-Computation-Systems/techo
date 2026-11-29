#!r6rs
;;; The feed suite: slice 8's (techo feed). All pure.
;;;
;;;   the cursor    its text both ways, each malformed form refused
;;;   the digest    known answers (FNV-1a, computed apart with python3), and
;;;                 each input changing it
;;;   the verdict   every case, boundaries too
;;;   the item      its JSON members, in order
;;;   the rules     no export is a name (rnrs) or (chezscheme) exports
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) library-exports)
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

;; parse : Any -> (U (List Natural Natural Natural) #f (List 'raised String))
(define (parse s) (attempt (lambda () (parse-cursor s))))

;;; The cursor's text

(test-equal "cursor-zero: 48 zeros" (zeros 48) cursor-zero)
(test-equal "make-cursor: all zero is the zero cursor" (zeros 48)
  (attempt (lambda () (make-cursor 0 0 0))))
(test-equal "make-cursor: 16 digits each, in order, lower case"
  (string-append "0000000000000020" "0000000000000abc" "00000000000000ff")
  (attempt (lambda () (make-cursor 32 #xabc #xff))))
(test-equal "make-cursor: a 64-bit digest fills its 16"
  "0000000000000001000000000000000affffffffffffffff"
  (attempt (lambda () (make-cursor 1 10 (- two64 1)))))
(test-equal "parse-cursor: the zero cursor" '(0 0 0) (parse cursor-zero))
(test-equal "round trip: ordinary" '(5 32 123456789)
  (parse (make-cursor 5 32 123456789)))
(test-equal "round trip: 2^63-1 in both parts" (list (- two63 1) (- two63 1) (- two64 1))
  (parse (make-cursor (- two63 1) (- two63 1) (- two64 1))))
(test-equal "round trip: resume equal to newest" '(7 7 0) (parse (make-cursor 7 7 0)))
(test-equal "parse-cursor: lower case a-f read" '(10 #xabcdef 0)
  (parse "000000000000000a0000000000abcdef0000000000000000"))

(test-equal "refused: 47 characters" #f (parse (zeros 47)))
(test-equal "refused: 49 characters" #f (parse (zeros 49)))
(test-equal "refused: the empty string" #f (parse ""))
(test-equal "refused: upper case" #f
  (parse "000000000000000A0000000000ABCDEF0000000000000000"))
(test-equal "refused: a minus" #f (parse (string-append "-" (zeros 47))))
(test-equal "refused: a minus inside a part" #f
  (parse (string-append (zeros 16) "-" (zeros 31))))
(test-equal "refused: a plus" #f (parse (string-append "+" (zeros 47))))
(test-equal "refused: #x" #f (parse (string-append "#x" (zeros 46))))
(test-equal "refused: #e" #f (parse (string-append "#e" (zeros 46))))
(test-equal "refused: a slash" #f (parse (string-append "1/2" (zeros 45))))
(test-equal "refused: an at sign" #f (parse (string-append "1@2" (zeros 45))))
(test-equal "refused: a space" #f (parse (string-append " " (zeros 47))))
(test-equal "refused: a trailing space" #f (parse (string-append (zeros 47) " ")))
(test-equal "refused: a non-ASCII character" #f
  (parse (string-append (zeros 47) (string (integer->char #x663)))))
(test-equal "refused: g, past f" #f (parse (string-append (zeros 47) "g")))
(test-equal "refused: a first part of 2^63" #f
  (parse (string-append "8000000000000000" (zeros 32))))
(test-equal "refused: a second part of 2^63" #f
  (parse (string-append (zeros 16) "8000000000000000" (zeros 16))))
(test-equal "refused: a first part of 2^64-1" #f
  (parse (string-append "ffffffffffffffff" "ffffffffffffffff" (zeros 16))))
(test-equal "refused: resume above newest" #f (parse (make-cursor 6 5 0)))
(test-equal "refused: resume above newest, by one at the top" #f
  (parse (make-cursor (- two63 1) (- two63 2) 0)))
(test-equal "refused: not a string" #f (parse 'abc))
(test-equal "refused: a number" #f (parse 0))

;;; The digest (known answers: python3, FNV-1a 64, bytes as in the plan)

(define node-a (make-bytevector 16 0))
(define node-b (u8-list->bytevector '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)))
(define node-b-rev (u8-list->bytevector '(16 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1)))
(define node-ff (make-bytevector 16 255))

;; digest : Natural Natural Bytevector Natural String -> (U Natural (List 'raised String))
(define (digest . args) (attempt (lambda () (apply row-digest args))))

(test-equal "digest: all zero, no op" 4672095441862941765 (digest 0 0 node-a 0 ""))
(test-equal "digest: a create" 2816334851678261741 (digest 1 2 node-b 3 "create"))
(test-equal "digest: a real-sized row" 14817868916981834893
  (digest 32 1700000000000 node-b 7 "update"))
(test-equal "digest: the top of every field, a non-ASCII op" 13860560989619039177
  (digest (- two63 1) (- two64 1) node-ff (- two64 1) "\xe9;"))
(test-assert "digest: always a 64-bit natural"
  (let ((d (digest 1 2 node-b 3 "create")))
    (and (integer? d) (exact? d) (<= 0 d) (< d two64))))
(test-equal "digest: seq changes it" 16335852865864570376 (digest 2 2 node-b 3 "create"))
(test-equal "digest: created changes it" 7538214196202262758 (digest 1 3 node-b 3 "create"))
(test-equal "digest: node changes it" 11203132617848655181 (digest 1 2 node-b-rev 3 "create"))
(test-equal "digest: revision changes it" 9594902452605515412 (digest 1 2 node-b 4 "create"))
(test-equal "digest: op changes it" 13661624221470466148 (digest 1 2 node-b 3 "update"))

;;; The verdict

;; verdict : (List Natural Natural Natural) Natural (U Natural #f) -> Symbol
(define (verdict c present d) (attempt (lambda () (cursor-verdict c present d))))

(test-equal "verdict: the zero cursor on an empty account" 'page (verdict '(0 0 0) 0 #f))
(test-equal "verdict: the zero cursor on an account with rows" 'page (verdict '(0 0 0) 9 42))
(test-equal "verdict: newest 0 with a digest expires" 'expired (verdict '(0 0 1) 0 #f))
(test-equal "verdict: newest 0 with a digest expires, rows present" 'expired (verdict '(0 0 1) 9 42))
(test-equal "verdict: newest 0 with a resume expires" 'expired (verdict '(1 0 0) 9 42))
(test-equal "verdict: cursor ahead of the account" 'expired (verdict '(3 6 77) 5 77))
(test-equal "verdict: cursor ahead by one" 'expired (verdict '(3 6 77) 5 #f))
(test-equal "verdict: cursor at the present newest, digest equal" 'page (verdict '(3 5 77) 5 77))
(test-equal "verdict: cursor below the newest, digest equal" 'page (verdict '(3 4 77) 5 77))
(test-equal "verdict: cursor at 1, digest equal" 'page (verdict '(0 1 77) 5 77))
(test-equal "verdict: no row at the cursor's newest" 'expired (verdict '(3 4 77) 5 #f))
(test-equal "verdict: the digest differs" 'expired (verdict '(3 4 77) 5 78))
(test-equal "verdict: the digest differs by the top bit" 'expired
  (verdict (list 3 4 (- two64 1)) 5 (- (- two64 1) two63)))
(test-equal "verdict: a digest of 0 is a digest, not a missing row" 'page (verdict '(1 4 0) 5 0))
(test-equal "verdict: a digest of 0 against a row that differs" 'expired (verdict '(1 4 0) 5 1))
(test-equal "verdict: a huge present newest" 'page
  (verdict (list 0 (- two63 1) 5) (- two63 1) 5))

;;; The item

;; item : Any ... -> Alist
(define (item . args) (attempt (lambda () (apply change-item args))))

(define node-json '(("id" . "n1") ("title" . "T")))

(test-equal "item: a plain item, no link member"
  `(("seq" . 5) ("op" . "update") ("id" . "abc") ("revision" . 3) ("created" . 1700)
    ("node" . ,node-json))
  (item 5 "update" "abc" 3 1700 'none node-json))
(test-equal "item: a link item"
  `(("seq" . 6) ("op" . "link") ("id" . "abc") ("revision" . 1) ("created" . 1701)
    ("link" . (("type" . "blocks") ("target" . "def")))
    ("node" . ,node-json))
  (item 6 "link" "abc" 1 1701 '("blocks" . "def") node-json))
(test-equal "item: an unknown link is null"
  `(("seq" . 7) ("op" . "unlink") ("id" . "abc") ("revision" . 2) ("created" . 1702)
    ("link" . null) ("node" . ,node-json))
  (item 7 "unlink" "abc" 2 1702 'unknown node-json))
(test-equal "item: a null node"
  '(("seq" . 8) ("op" . "purge") ("id" . "abc") ("revision" . 4) ("created" . 1703)
    ("node" . null))
  (item 8 "purge" "abc" 4 1703 'none 'null))
(test-equal "item: a link and a null node"
  '(("seq" . 9) ("op" . "link") ("id" . "abc") ("revision" . 1) ("created" . 1704)
    ("link" . (("type" . "refs") ("target" . "zzz"))) ("node" . null))
  (item 9 "link" "abc" 1 1704 '("refs" . "zzz") 'null))

;;; The rules

(test-equal "no export is a name (rnrs) or (chezscheme) exports"
  '()
  (attempt (lambda ()
             (let ((taken (append (library-exports '(rnrs)) (library-exports '(chezscheme)))))
               (filter (lambda (name) (memq name taken)) (library-exports '(techo feed)))))))

(test-equal "names: exactly the pinned interface"
  '(change-item cursor-verdict cursor-zero make-cursor parse-cursor row-digest)
  (attempt (lambda ()
             (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                        (library-exports '(techo feed))))))

(test-end "feed")

(exit (suite-exit-status runner))
