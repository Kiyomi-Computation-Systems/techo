#!r6rs
;;; (openapi-yaml): a JSON value as YAML, and back, for docs/openapi.yaml
;;; (slice 13). A value is as (jsonparse easy) holds JSON: an object an
;;; alist with string keys, in order, '() the empty one; an array a
;;; vector; a string; a number; #t, #f; the symbol null. Test-only: it
;;; lives in tests/. Pure.
;;;
;;; The writer writes one subset of YAML 1.2, block style:
;;;
;;;   - two spaces a level. A key's mapping or sequence is on the lines
;;;     after it, two spaces in; an item's mapping or sequence begins on
;;;     its dash's line ("- key: value", "- - item").
;;;   - keys in the value's order. A key is plain only when it matches
;;;     [A-Za-z_][A-Za-z0-9_-]* and is none of YAML's special words (true
;;;     false null yes no on off y n ~, in any case); else double-quoted.
;;;   - every string double-quoted, with JSON's escapes, and \uXXXX (lower
;;;     case) for a control character, U+007F to U+009F, U+2028, U+2029,
;;;     U+FEFF, U+FFFE and U+FFFF. But a string with a newline that a
;;;     literal block holds as it is (block-string?) is a literal block:
;;;     `|` when it ends in one newline, `|-` when it ends in none.
;;;   - numbers, true, false and null bare; [] and {} for the empty ones.
;;;   - one newline at the end; no tab; no line that ends in a space.
;;;
;;; The reader reads that subset and raises on anything else, so a text it
;;; reads is exactly the text the writer writes of what it read. Each
;;; refusal is an &error whose who is yaml-read, whose message says what
;;; was refused, and whose first irritant is the line, from 1.
(library (openapi-yaml)
  (export yaml-write yaml-read)
  (import (rnrs))

  ;;; Shared

  (define special-words '("true" "false" "null" "yes" "no" "on" "off" "y" "n" "~"))

  (define (ascii-letter? c) (or (char<=? #\a c #\z) (char<=? #\A c #\Z)))
  (define (ascii-digit? c) (char<=? #\0 c #\9))
  (define (key-char? c) (or (ascii-letter? c) (ascii-digit? c) (char=? c #\_) (char=? c #\-)))

  ;; plain-key? : String -> Boolean     whether key K is written without quotes
  (define (plain-key? k)
    (and (> (string-length k) 0)
         (let ((c (string-ref k 0))) (or (ascii-letter? c) (char=? c #\_)))
         (for-all key-char? (string->list k))
         (not (member (string-downcase k) special-words))))

  ;; escaped-code? : Natural -> Boolean     whether a code point is written \uXXXX
  (define (escaped-code? n)
    (or (< n #x20) (<= #x7F n #x9F) (= n #x2028) (= n #x2029) (= n #xFEFF) (= n #xFFFE) (= n #xFFFF)))

  (define (spaces n) (make-string n #\space))

  ;; split-lines : String -> (Listof String)     S cut at each newline
  (define (split-lines s)
    (let loop ((i 0) (start 0) (acc '()))
      (cond ((= i (string-length s)) (reverse (cons (substring s start i) acc)))
            ((char=? (string-ref s i) #\newline) (loop (+ i 1) (+ i 1) (cons (substring s start i) acc)))
            (else (loop (+ i 1) start acc)))))

  (define (ends-in-space? l)
    (and (> (string-length l) 0) (char=? (string-ref l (- (string-length l) 1)) #\space)))

  (define (ends-in-newline? s)
    (and (> (string-length s) 0) (char=? (string-ref s (- (string-length s) 1)) #\newline)))

  ;; block-body : String -> String     S less its final newline, if it has one
  (define (block-body s)
    (if (ends-in-newline? s) (substring s 0 (- (string-length s) 1)) s))

  ;; block-string? : String -> Boolean
  ;; Whether S is written as a literal block: it holds a newline; nothing
  ;; but its newlines would be escaped; and its lines, the final newline
  ;; left off, begin with one that is not empty and begins with no space,
  ;; end with one that is not empty, and none ends in a space. Such a block
  ;; reads back as S, its indentation found from its first line.
  (define (block-string? s)
    (let ((lines (split-lines (block-body s))))
      (and (exists (lambda (c) (char=? c #\newline)) (string->list s))
           (for-all (lambda (c) (or (char=? c #\newline) (not (escaped-code? (char->integer c)))))
                    (string->list s))
           (not (string=? (car lines) ""))
           (not (char=? (string-ref (car lines) 0) #\space))
           (not (string=? (car (reverse lines)) ""))
           (not (exists ends-in-space? lines)))))

  ;; json-object? : Any -> Boolean     an alist with string keys
  (define (json-object? v)
    (and (list? v) (for-all (lambda (m) (and (pair? m) (string? (car m)))) v)))

  ;;; The writer

  (define (hex4 n)
    (let ((s (string-downcase (number->string n 16))))
      (string-append (make-string (- 4 (string-length s)) #\0) s)))

  ;; quoted : String -> String     S double-quoted, with JSON's escapes
  (define (quoted s)
    (call-with-string-output-port
     (lambda (p)
       (put-char p #\")
       (string-for-each
        (lambda (c)
          (let ((n (char->integer c)))
            (cond ((char=? c #\") (put-string p "\\\""))
                  ((char=? c #\\) (put-string p "\\\\"))
                  ((= n 8) (put-string p "\\b"))
                  ((= n 9) (put-string p "\\t"))
                  ((= n 10) (put-string p "\\n"))
                  ((= n 12) (put-string p "\\f"))
                  ((= n 13) (put-string p "\\r"))
                  ((escaped-code? n) (put-string p (string-append "\\u" (hex4 n))))
                  (else (put-char p c)))))
        s)
       (put-char p #\"))))

  (define (key-text k) (if (plain-key? k) k (quoted k)))

  ;; number-text : Number -> (U String #f)     a JSON number's text; #f for one JSON cannot hold
  (define (number-text v)
    (cond ((and (integer? v) (exact? v)) (number->string v))
          ((and (flonum? v) (flfinite? v)) (number->string v))
          (else #f)))

  (define (refuse v message) (error 'yaml-write message v))

  ;; check-keys : Object -> Void     raises on a key given twice
  (define (check-keys v)
    (let loop ((ms v) (seen '()))
      (unless (null? ms)
        (when (member (caar ms) seen) (refuse (caar ms) "a key given twice"))
        (loop (cdr ms) (cons (caar ms) seen)))))

  ;; inline : Json -> (U String #f)
  ;; V's text on its key's or its dash's line; #f for a non-empty mapping
  ;; or sequence, or a block string, which take lines of their own.
  (define (inline v)
    (cond ((string? v) (if (block-string? v) #f (quoted v)))
          ((eq? v #t) "true")
          ((eq? v #f) "false")
          ((eq? v 'null) "null")
          ((number? v) (or (number-text v) (refuse v "a number JSON cannot hold")))
          ((vector? v) (if (= (vector-length v) 0) "[]" #f))
          ((null? v) "{}")
          ((json-object? v) (check-keys v) #f)
          (else (refuse v "not a JSON value"))))

  (define (block-header s) (if (ends-in-newline? s) "|" "|-"))

  ;; block-content : String Natural -> (Listof String)     S's lines at INDENT, an empty one empty
  (define (block-content s indent)
    (map (lambda (l) (if (string=? l "") "" (string-append (spaces indent) l)))
         (split-lines (block-body s))))

  ;; lines : Json Natural -> (Listof String)
  ;; V, a non-empty mapping or sequence, as lines that begin with INDENT spaces.
  (define (lines v indent)
    (if (vector? v)
        (apply append (map (lambda (item) (item-lines item indent)) (vector->list v)))
        (apply append (map (lambda (m) (member-lines (car m) (cdr m) indent)) v))))

  (define (member-lines key v indent)
    (let ((head (string-append (spaces indent) (key-text key) ":"))
          (text (inline v)))
      (cond (text (list (string-append head " " text)))
            ((string? v) (cons (string-append head " " (block-header v)) (block-content v (+ indent 2))))
            (else (cons head (lines v (+ indent 2)))))))

  (define (item-lines v indent)
    (let ((dash (string-append (spaces indent) "- "))
          (text (inline v)))
      (cond (text (list (string-append dash text)))
            ((string? v) (cons (string-append dash (block-header v)) (block-content v (+ indent 2))))
            (else (let ((ls (lines v (+ indent 2))))
                    (cons (string-append dash (substring (car ls) (+ indent 2) (string-length (car ls))))
                          (cdr ls)))))))

  ;; yaml-write : Json -> String
  ;; V as the subset's text, ending in one newline. A value JSON cannot
  ;; hold, a list that is no object among them, and an object that gives a
  ;; key twice, raise an &error whose who is yaml-write.
  (define (yaml-write v)
    (let* ((text (inline v))
           (ls (cond (text (list text))
                     ((string? v) (cons (block-header v) (block-content v 2)))
                     (else (lines v 0)))))
      (call-with-string-output-port
       (lambda (p) (for-each (lambda (l) (put-string p l) (put-char p #\newline)) ls)))))

  ;;; The reader

  ;; json-number? : String -> Boolean     whether S is a number by JSON's grammar
  (define (json-number? s)
    (let ((len (string-length s)))
      (define (digits-from j)
        (let loop ((k j)) (if (and (< k len) (ascii-digit? (string-ref s k))) (loop (+ k 1)) k)))
      (let* ((j (if (and (> len 0) (char=? (string-ref s 0) #\-)) 1 0))
             (k (digits-from j)))
        (and (> k j)
             (or (= k (+ j 1)) (not (char=? (string-ref s j) #\0)))
             (let ((k (if (and (< k len) (char=? (string-ref s k) #\.))
                          (let ((m (digits-from (+ k 1)))) (and (> m (+ k 1)) m))
                          k)))
               (and k
                    (let ((k (if (and (< k len) (memv (string-ref s k) '(#\e #\E)))
                                 (let* ((k1 (+ k 1))
                                        (k1 (if (and (< k1 len) (memv (string-ref s k1) '(#\+ #\-))) (+ k1 1) k1))
                                        (m (digits-from k1)))
                                   (and (> m k1) m))
                                 k)))
                      (and k (= k len)))))))))

  (define (hex-value c)
    (cond ((ascii-digit? c) (- (char->integer c) 48))
          ((char<=? #\a c #\f) (- (char->integer c) 87))
          ((char<=? #\A c #\F) (- (char->integer c) 55))
          (else #f)))

  ;; read-quoted : String Natural Natural -> (values String Natural)
  ;; The double-quoted string at START of C, on line N, and the index after
  ;; its closing quote.
  (define (read-quoted c start n)
    (let ((len (string-length c)))
      (let loop ((j (+ start 1)) (acc '()))
        (when (>= j len) (error 'yaml-read "a string with no closing quote" n))
        (let ((ch (string-ref c j)))
          (cond
           ((char=? ch #\") (values (list->string (reverse acc)) (+ j 1)))
           ((char=? ch #\\)
            (when (>= (+ j 1) len) (error 'yaml-read "a string with no closing quote" n))
            (let ((e (string-ref c (+ j 1))))
              (case e
                ((#\") (loop (+ j 2) (cons #\" acc)))
                ((#\\) (loop (+ j 2) (cons #\\ acc)))
                ((#\b) (loop (+ j 2) (cons (integer->char 8) acc)))
                ((#\t) (loop (+ j 2) (cons (integer->char 9) acc)))
                ((#\n) (loop (+ j 2) (cons (integer->char 10) acc)))
                ((#\f) (loop (+ j 2) (cons (integer->char 12) acc)))
                ((#\r) (loop (+ j 2) (cons (integer->char 13) acc)))
                ((#\u)
                 (let ((digits (and (<= (+ j 6) len)
                                    (map hex-value (string->list (substring c (+ j 2) (+ j 6)))))))
                   (unless (and digits (for-all (lambda (d) d) digits))
                     (error 'yaml-read "an escape the writer never writes" n (string #\\ e)))
                   (let ((code (fold-left (lambda (acc d) (+ (* acc 16) d)) 0 digits)))
                     (when (<= #xD800 code #xDFFF) (error 'yaml-read "an escaped surrogate" n))
                     (loop (+ j 6) (cons (integer->char code) acc)))))
                (else (error 'yaml-read "an escape the writer never writes" n (string #\\ e))))))
           (else (loop (+ j 1) (cons ch acc))))))))

  ;; scalar : String Natural -> Json     the scalar that is all of C, on line N
  (define (scalar c n)
    (cond ((string=? c "true") #t)
          ((string=? c "false") #f)
          ((string=? c "null") 'null)
          ((string=? c "[]") (vector))
          ((string=? c "{}") '())
          ((char=? (string-ref c 0) #\")
           (let-values (((s end) (read-quoted c 0 n)))
             (unless (= end (string-length c)) (error 'yaml-read "a value the writer never writes" n c))
             s))
          ((json-number? c) (string->number c))
          (else (error 'yaml-read "a value the writer never writes" n c))))

  ;; entry? : String -> Boolean     whether a line's content is a sequence entry
  (define (entry? c)
    (or (string=? c "-")
        (and (>= (string-length c) 2) (char=? (string-ref c 0) #\-) (char=? (string-ref c 1) #\space))))

  ;; key-head : String Natural -> (U (Pair String (U String #f)) #f)
  ;; When C begins with a key and its colon: the key, and the text after
  ;; ": ", or #f when the line ends at the colon. #f when C begins with no
  ;; key. N is the line, for a string's refusal.
  (define (key-head c n)
    (let ((len (string-length c)))
      (define (after key j)
        (cond ((not (and (< j len) (char=? (string-ref c j) #\:))) #f)
              ((= (+ j 1) len) (cons key #f))
              ((and (< (+ j 2) len) (char=? (string-ref c (+ j 1)) #\space))
               (cons key (substring c (+ j 2) len)))
              (else #f)))
      (cond ((= len 0) #f)
            ((char=? (string-ref c 0) #\")
             (let-values (((key end) (read-quoted c 0 n))) (after key end)))
            ((or (ascii-letter? (string-ref c 0)) (char=? (string-ref c 0) #\_))
             (let loop ((j 0))
               (if (and (< j len) (key-char? (string-ref c j)))
                   (loop (+ j 1))
                   (after (substring c 0 j) j))))
            (else #f))))

  ;; parse : (Vectorof (Pair Natural String)) -> Json
  ;; The value of LINES, each its indentation and the rest. A compact form
  ;; ("- key: v", "- - x") is read by moving the line's rest two columns
  ;; in, so LINES is changed: the reader makes it afresh for each text.
  (define (parse lines)
    (let ((i 0) (count (vector-length lines)))
      (define (more?) (< i count))
      (define (indent) (car (vector-ref lines i)))
      (define (content) (cdr (vector-ref lines i)))
      (define (fail message . irritants) (apply error 'yaml-read message (+ i 1) irritants))
      (define (fail-at n message . irritants) (apply error 'yaml-read message n irritants))

      ;; value-text : String Natural Natural -> Json
      ;; The value T on line N, i past it: a literal block's header, with
      ;; its content at COL, or a scalar.
      (define (value-text t col n)
        (if (or (string=? t "|") (string=? t "|-"))
            (block t col n)
            (scalar t n)))

      ;; block : String Natural Natural -> String
      ;; The literal block whose header H is on line N, its content at COL.
      (define (block h col n)
        (let loop ((acc '()))
          (if (and (more?) (or (string=? (content) "") (>= (indent) col)))
              (let ((l (vector-ref lines i)))
                (set! i (+ i 1))
                (loop (cons (if (string=? (cdr l) "") "" (string-append (spaces (- (car l) col)) (cdr l)))
                            acc)))
              (let ((ls (reverse acc)))
                (when (null? ls) (fail-at n "a block scalar the writer never writes"))
                (let ((s (string-append
                          (call-with-string-output-port
                           (lambda (p)
                             (put-string p (car ls))
                             (for-each (lambda (l) (put-char p #\newline) (put-string p l)) (cdr ls))))
                          (if (string=? h "|") "\n" ""))))
                  (unless (block-string? s) (fail-at n "a block scalar the writer never writes"))
                  s)))))

      ;; after : Natural -> Void     the line after a collection at N must be outside it
      (define (after n)
        (when (more?)
          (cond ((string=? (content) "") (fail "an empty line outside a block"))
                ((> (indent) n) (fail "a line indented too far"))
                ((= (indent) n) (fail "a mapping and a sequence at one indentation")))))

      ;; node : Natural -> Json     the mapping or sequence whose first line, at N, is line i
      (define (node n)
        (let ((c (content)))
          (cond ((string=? c "") (fail "an empty line outside a block"))
                ((entry? c) (sequence n))
                ((key-head c (+ i 1)) (mapping n))
                (else (fail "a line that is no key and no entry")))))

      (define (sequence n)
        (let loop ((acc '()))
          (if (and (more?) (= (indent) n) (entry? (content)))
              (let ((c (content)) (here (+ i 1)))
                (when (string=? c "-") (fail "an entry with nothing after its dash"))
                (let ((t (substring c 2 (string-length c))))
                  (cond ((or (entry? t) (key-head t here))
                         (vector-set! lines i (cons (+ n 2) t))
                         (loop (cons (node (+ n 2)) acc)))
                        (else
                         (set! i (+ i 1))
                         (loop (cons (value-text t (+ n 2) here) acc))))))
              (begin (after n) (list->vector (reverse acc))))))

      (define (mapping n)
        (let loop ((acc '()))
          (if (and (more?) (= (indent) n) (not (string=? (content) "")) (not (entry? (content))))
              (let* ((here (+ i 1))
                     (head (key-head (content) here)))
                (unless head (fail "a line that is no key and no entry"))
                (let ((key (car head)) (text (cdr head)))
                  (when (assoc key acc) (fail "a key given twice" key))
                  (set! i (+ i 1))
                  (let ((v (if text
                               (value-text text (+ n 2) here)
                               (begin
                                 (unless (and (more?) (= (indent) (+ n 2)) (not (string=? (content) "")))
                                   (fail-at here "a key with no value" key))
                                 (node (+ n 2))))))
                    (loop (cons (cons key v) acc)))))
              (begin (after n) (reverse acc)))))

      (let ((v (let ((c (content)))
                 (cond ((string=? c "") (fail "an empty line outside a block"))
                       ((> (indent) 0) (fail "a line indented too far"))
                       ((or (entry? c) (key-head c 1)) (node 0))
                       (else (set! i 1) (value-text c 2 1))))))
        (when (more?) (fail "text after the value"))
        v)))

  ;; yaml-read : String -> Json
  ;; The value TEXT holds, when TEXT is in the writer's subset and is what
  ;; the writer writes of that value. Anything else raises an &error whose
  ;; who is yaml-read: a tab, a carriage return, a line that ends in a
  ;; space, no final newline, a flow collection with content, a plain
  ;; string, a comment, a key given twice, a key or a string written
  ;; another way, an indentation not two spaces a level. A TEXT that is no
  ;; string is an assertion violation.
  (define (yaml-read text)
    (unless (string? text) (assertion-violation 'yaml-read "the text is a string" text))
    (let ((len (string-length text)))
      (unless (ends-in-newline? text) (error 'yaml-read "the text does not end with a newline"))
      (let ((raw (split-lines (substring text 0 (- len 1)))))
        (let check ((ls raw) (n 1))
          (unless (null? ls)
            (let ((l (car ls)))
              (cond ((exists (lambda (c) (char=? c #\tab)) (string->list l)) (error 'yaml-read "a tab" n))
                    ((exists (lambda (c) (char=? c #\return)) (string->list l))
                     (error 'yaml-read "a carriage return" n))
                    ((ends-in-space? l) (error 'yaml-read "a line that ends in a space" n))))
            (check (cdr ls) (+ n 1))))
        (let* ((lines (list->vector
                       (map (lambda (l)
                              (let count ((k 0))
                                (if (and (< k (string-length l)) (char=? (string-ref l k) #\space))
                                    (count (+ k 1))
                                    (cons k (substring l k (string-length l))))))
                            raw)))
               (value (parse lines)))
          (unless (string=? (yaml-write value) text) (error 'yaml-read "not as the writer writes it"))
          value))))
)
