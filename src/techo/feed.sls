#!r6rs
;;; (techo feed): slice 8's change feed, what needs no database. Pure: no
;;; I/O, no clock.
;;;
;;;   cursor-zero     the cursor before any change
;;;   make-cursor     resume seq, newest seq and digest to 48 hex digits
;;;   parse-cursor    a client's text to those three numbers, or #f
;;;   row-digest      a change row's 64-bit FNV-1a check
;;;   cursor-verdict  'page or 'expired, from the cursor and the account now
;;;   change-item     one feed item as the JSON writer's alist
;;;
;;; Nothing here raises on a client's text, and the text is never read by
;;; string->number (in radix 16 it takes "-..f", "#e...", "a/b" and "a@b").
(library (techo feed)
  (export cursor-zero make-cursor parse-cursor row-digest cursor-verdict change-item)
  (import (rnrs))

  ;; two63, two64 : Natural
  (define two63 (expt 2 63))
  (define two64 (expt 2 64))

  ;; cursor-zero : String
  ;; 48 zeros: valid on any account, empty or not.
  (define cursor-zero (make-string 48 #\0))

  ;; hex16 : Natural -> String
  ;; N as 16 lower-case hex digits, zero-padded.
  (define (hex16 n)
    (let ((s (string-downcase (number->string n 16))))
      (string-append (make-string (- 16 (string-length s)) #\0) s)))

  ;; make-cursor : Natural Natural Natural -> String
  ;; Resume seq, newest seq and digest, 16 digits each, in that order.
  ;; Each must be below 2^64, else an assertion violation.
  (define (make-cursor resume newest digest)
    (for-each (lambda (n)
                (unless (and (integer? n) (exact? n) (<= 0 n) (< n two64))
                  (assertion-violation 'make-cursor "a cursor part is a 64-bit natural" n)))
              (list resume newest digest))
    (string-append (hex16 resume) (hex16 newest) (hex16 digest)))

  ;; hex-value : Char -> (U Natural #f)
  ;; 0-9 and a-f only, so a cursor has one spelling.
  (define (hex-value c)
    (cond ((and (char>=? c #\0) (char<=? c #\9)) (- (char->integer c) 48))
          ((and (char>=? c #\a) (char<=? c #\f)) (- (char->integer c) 87))
          (else #f)))

  ;; part : String Natural -> (U Natural #f)
  ;; The 16 digits of S from START, or #f at the first that is no digit.
  (define (part s start)
    (let loop ((i start) (acc 0))
      (if (= i (+ start 16))
          acc
          (let ((v (hex-value (string-ref s i))))
            (and v (loop (+ i 1) (+ (* acc 16) v)))))))

  ;; parse-cursor : String -> (U (List Natural Natural Natural) #f)
  ;; Exactly 48 characters of 0-9a-f; the first two parts below 2^63;
  ;; resume <= newest. Anything else, a non-string too, is #f.
  (define (parse-cursor s)
    (and (string? s)
         (= (string-length s) 48)
         (let ((resume (part s 0)) (newest (part s 16)) (digest (part s 32)))
           (and resume newest digest
                (< resume two63) (< newest two63)
                (<= resume newest)
                (list resume newest digest)))))

  ;; be8 : Natural -> (Listof Natural)
  ;; N's low 64 bits as 8 bytes, big-endian.
  (define (be8 n)
    (let loop ((i 7) (acc '()))
      (if (< i 0)
          acc
          (loop (- i 1) (cons (bitwise-and (bitwise-arithmetic-shift-right n (* 8 (- 7 i))) 255)
                              acc)))))

  ;; row-digest : Natural Natural Bytevector Natural String -> Natural
  ;; 64-bit FNV-1a over seq (8 bytes big-endian), created (8), the node's
  ;; 16 bytes, revision (8) and the op's UTF-8 bytes.
  (define (row-digest seq created node revision op)
    (let ((bytes (append (be8 seq) (be8 created) (bytevector->u8-list node) (be8 revision)
                         (bytevector->u8-list (string->utf8 op)))))
      (let loop ((bs bytes) (h 14695981039346656037))
        (if (null? bs)
            h
            (loop (cdr bs)
                  (mod (* (bitwise-xor h (car bs)) 1099511628211) two64))))))

  ;; cursor-verdict : (List Natural Natural Natural) Natural (U Natural #f)
  ;;                  -> (U 'page 'expired)
  ;; CURSOR is (resume newest digest); PRESENT is the account's newest seq
  ;; (0 for none); DIGEST is that of the row now at the cursor's newest seq,
  ;; #f when there is none.
  (define (cursor-verdict cursor present digest)
    (let ((resume (car cursor)) (newest (cadr cursor)) (want (caddr cursor)))
      (cond ((= newest 0) (if (and (= want 0) (= resume 0)) 'page 'expired))
            ((> newest present) 'expired)
            ((not digest) 'expired)
            ((not (= digest want)) 'expired)
            (else 'page))))

  ;; change-item : Natural String String Natural Natural
  ;;               (U (Pair String String) 'none 'unknown) Any -> Alist
  ;; Members: seq, op, id, revision, created, link (unless LINK is 'none:
  ;; an object, or null for 'unknown), node (NODE's alist, or null).
  (define (change-item seq op id revision created link node)
    (append (list (cons "seq" seq) (cons "op" op) (cons "id" id)
                  (cons "revision" revision) (cons "created" created))
            (cond ((eq? link 'none) '())
                  ((eq? link 'unknown) (list (cons "link" 'null)))
                  (else (list (cons "link" (list (cons "type" (car link))
                                                 (cons "target" (cdr link)))))))
            (list (cons "node" node)))))
