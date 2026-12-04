;;; (techo feed): the change feed and its cursor, what needs no database.
;;; Pure: no I/O, no clock.
;;;
;;;   mark->string    a restore mark as the 16 hex digits Techo-Mark shows
;;;   parse-mark      a client's Techo-Mark text to the mark, or 'invalid
;;;   zero-cursor     the cursor before any change, for a file's mark
;;;   make-cursor     resume, newest, digest and mark to 64 hex digits
;;;   parse-cursor    a client's text to those four numbers, 'old for a
;;;                   slice 8 (48 digit) cursor, or #f
;;;   row-digest      a change row's 64-bit FNV-1a check, its request ID
;;;                   too where it has one
;;;   cursor-verdict  'page or 'expired, from the cursor, the account now and
;;;                   the file's mark
;;;   change-item     one feed item as the JSON writer's alist, its request
;;;                   among it
;;;
;;; Nothing here raises on a client's text, and the text is never read by
;;; string->number (in radix 16 it takes "-..f", "#e...", "a/b" and "a@b").
(library (techo feed)
  (export mark->string parse-mark zero-cursor make-cursor parse-cursor row-digest cursor-verdict
          change-item)
  (import (rnrs))

  ;; two63, two64 : Natural
  (define two63 (expt 2 63))
  (define two64 (expt 2 64))

  ;; hex16 : Natural -> String
  ;; N as 16 lower-case hex digits, zero-padded.
  (define (hex16 n)
    (let ((s (string-downcase (number->string n 16))))
      (string-append (make-string (- 16 (string-length s)) #\0) s)))

  ;; make-cursor : Natural Natural Natural Natural -> String
  ;; Resume seq, newest seq, digest and mark, 16 digits each, in that order,
  ;; each written by hex16, as mark->string writes a mark: a cursor's last
  ;; 16 digits are mark->string of its mark (slice 11). Each must be below
  ;; 2^64, else an assertion violation.
  (define (make-cursor resume newest digest mark)
    (for-each (lambda (n)
                (unless (and (integer? n) (exact? n) (<= 0 n) (< n two64))
                  (assertion-violation 'make-cursor "a cursor part is a 64-bit natural" n)))
              (list resume newest digest mark))
    (string-append (hex16 resume) (hex16 newest) (hex16 digest) (hex16 mark)))

  ;; zero-cursor : Natural -> String
  ;; The cursor before any change, for a file whose mark is MARK.
  (define (zero-cursor mark) (make-cursor 0 0 0 mark))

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

  ;;; The restore mark's text (slice 11)

  ;; mark? : Any -> Boolean     an exact integer, 1 to 2^63 - 1: a file's
  ;; restore mark, as node-store's set-restore-mark! takes it
  (define (mark? n) (and (integer? n) (exact? n) (<= 1 n) (< n two63)))

  ;; mark->string : Natural -> String
  ;; MARK, a file's restore mark (1 to 2^63 - 1), as Techo-Mark shows it:
  ;; 16 lower-case hex digits, zero-padded, by hex16, which writes a
  ;; cursor's parts, so a cursor's last 16 digits are this text of its
  ;; mark. parse-mark reads it back. What is no mark is an assertion
  ;; violation, who mark->string.
  (define (mark->string mark)
    (unless (mark? mark)
      (assertion-violation 'mark->string "a restore mark is an exact integer, 1 to 2^63 - 1" mark))
    (hex16 mark))

  ;; parse-mark : Any -> (U Natural 'invalid)
  ;; A Techo-Mark field's value: exactly 16 characters of 0-9a-f (lower
  ;; case only, as part reads a cursor's), worth 1 to 2^63 - 1, is the mark.
  ;; Anything else is 'invalid: another length, a capital, any other
  ;; character, white space anywhere (the server trims a field before any
  ;; handler, so none is trimmed here), 16 zeros, 2^63 and above, what is
  ;; no string. Never raises.
  (define (parse-mark x)
    (or (and (string? x)
             (= (string-length x) 16)
             (let ((n (part x 0)))
               (and n (mark? n) n)))
        'invalid))

  ;; parse-cursor : Any -> (U (List Natural Natural Natural Natural) 'old #f)
  ;; 64 characters of 0-9a-f; resume, newest and mark below 2^63; resume <=
  ;; newest: the four numbers. 'old when slice 8's parser would have taken
  ;; the text: 48 characters of 0-9a-f, the first two parts below 2^63,
  ;; resume <= newest. Anything else, a non-string too, is #f. Never raises.
  (define (parse-cursor s)
    (and (string? s)
         (case (string-length s)
           ((64) (let ((resume (part s 0)) (newest (part s 16))
                       (digest (part s 32)) (mark (part s 48)))
                   (and resume newest digest mark
                        (< resume two63) (< newest two63) (< mark two63)
                        (<= resume newest)
                        (list resume newest digest mark))))
           ((48) (let ((resume (part s 0)) (newest (part s 16)) (digest (part s 32)))
                   (and resume newest digest
                        (< resume two63) (< newest two63)
                        (<= resume newest)
                        'old)))
           (else #f))))

    ;; be8 : Natural -> (Listof Natural)
  ;; N's low 64 bits as 8 bytes, big-endian.
  (define (be8 n)
    (let loop ((i 7) (acc '()))
      (if (< i 0)
          acc
          (loop (- i 1) (cons (bitwise-and (bitwise-arithmetic-shift-right n (* 8 (- 7 i))) 255)
                              acc)))))

  ;; field : (U String Bytevector #f) -> (Listof Natural)
  ;; One length-led field: 255 for #f, else a length byte (0 to 254) and the
  ;; bytes (UTF-8 for a string). A longer field is an assertion violation.
  (define (field x)
    (if (not x)
        '(255)
        (let ((bv (if (string? x) (string->utf8 x) x)))
          (when (> (bytevector-length bv) 254)
            (assertion-violation 'row-digest "a field is at most 254 bytes" x))
          (cons (bytevector-length bv) (bytevector->u8-list bv)))))

  ;; row-digest : Natural Natural Bytevector Natural String (U String #f) (U Bytevector #f)
  ;;              (U Bytevector #f) -> Natural
  ;; 64-bit FNV-1a over seq (8 bytes big-endian), created (8), the node's
  ;; 16 bytes, revision (8), then op, type and target, each as `field`;
  ;; then REQUEST, the row's request ID, as one more `field` only when the
  ;; row has one (slice 10). A row without, given #f, digests as before
  ;; migration 11, so no cursor made before it expires.
  (define (row-digest seq created node revision op type target request)
    (let ((bytes (append (be8 seq) (be8 created) (bytevector->u8-list node) (be8 revision)
                         (field op) (field type) (field target)
                         (if request (field request) '()))))
      (let loop ((bs bytes) (h 14695981039346656037))
        (if (null? bs)
            h
            (loop (cdr bs)
                  (mod (* (bitwise-xor h (car bs)) 1099511628211) two64))))))

  ;; cursor-verdict : (List Natural Natural Natural Natural) Natural (U Natural #f)
  ;;                  Natural -> (U 'page 'expired)
  ;; CURSOR is (resume newest digest mark); PRESENT is the account's newest
  ;; seq (0 for none); DIGEST is that of the row now at the cursor's newest
  ;; seq, #f when there is none; MARK is the file's. A cursor of another
  ;; mark is expired, the zero cursor too.
  (define (cursor-verdict cursor present digest mark)
    (let ((resume (car cursor)) (newest (cadr cursor)) (want (caddr cursor)))
      (cond ((not (= (cadddr cursor) mark)) 'expired)
            ((= newest 0) (if (and (= want 0) (= resume 0)) 'page 'expired))
            ((> newest present) 'expired)
            ((not digest) 'expired)
            ((not (= digest want)) 'expired)
            (else 'page))))

  ;; change-item : Natural String String Natural Natural
  ;;               (U (Pair String String) 'none 'unknown) Any (U String #f) -> Alist
  ;; Members: seq, op, id, revision, created, link (unless LINK is 'none:
  ;; an object, or null for 'unknown), request (the ID's 36-character
  ;; text, request-id->string's, or null for #f: slice 10), node (NODE's
  ;; alist, or null).
  (define (change-item seq op id revision created link node request)
    (append (list (cons "seq" seq) (cons "op" op) (cons "id" id)
                  (cons "revision" revision) (cons "created" created))
            (cond ((eq? link 'none) '())
                  ((eq? link 'unknown) (list (cons "link" 'null)))
                  (else (list (cons "link" (list (cons "type" (car link))
                                                 (cons "target" (cdr link)))))))
            (list (cons "request" (or request 'null)))
            (list (cons "node" node)))))
