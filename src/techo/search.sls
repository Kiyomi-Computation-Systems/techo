#!r6rs
;;; (techo search): slice 7b's search words, judged before any job. Pure: no
;;; database, no clock.
;;;
;;;   the caps       256 characters, 10 terms, 16 words, 1 prefix, a prefix
;;;                  of 2 letters; an excerpt's 240 characters, 80 before
;;;                  the match, from a body of at most 16,384 bytes
;;;   parse-query    a request's q: its terms, or 'invalid
;;;   match-text     the terms as FTS5's match, the owner inside it
;;;
;;; Nothing here raises, and no condition carries a query.
(library (techo search)
  (export query-cap query-term-cap query-word-cap query-prefix-cap prefix-floor
          excerpt-cap excerpt-lead excerpt-body-cap parse-query match-text)
  (import (rnrs))

  ;; query-cap : Natural
  ;; The most characters a q may hold, counted before any is read.
  (define query-cap 256)

  ;; query-term-cap : Natural
  ;; The most terms a q may hold, once repeats are dropped.
  (define query-term-cap 10)

  ;; query-word-cap : Natural
  ;; The most words a q may hold in all, once repeats are dropped: each
  ;; term's runs of letters or digits, a phrase's every word, a prefix's
  ;; too (E2). A term with no such run counts none.
  (define query-word-cap 16)

  ;; query-prefix-cap : Natural
  ;; The most prefix terms a q may hold. No end date (slice 7c's D5): a
  ;; prefix costs by the whole server's data.
  (define query-prefix-cap 1)

  ;; prefix-floor : Natural
  ;; The fewest letters or digits a prefix's last run must hold.
  (define prefix-floor 2)

  ;; excerpt-cap : Natural
  ;; The most characters of an excerpt, a newest body's own text (E1, D4).
  (define excerpt-cap 240)

  ;; excerpt-lead : Natural
  ;; The characters an excerpt shows before the body's first match, fewer
  ;; when the match is near the start, more when it is near the end: the
  ;; excerpt is moved back to fill excerpt-cap (slice 7c's D4, E1).
  (define excerpt-lead 80)

  ;; excerpt-body-cap : Natural
  ;; The most bytes of UTF-8 a body may hold for its excerpt to show the
  ;; match; a longer one shows its opening. Bytes, not characters: FTS5's
  ;; highlight, which finds the match, costs by them, the square of a row's
  ;; matches, and no interrupt stops it inside one row (slice 7c's D4, E3).
  (define excerpt-body-cap 16384)

  ;; Term = (Pair (U 'word 'phrase 'prefix) String)

  ;; stripped-letter? : Char -> Boolean
  ;; The 21 code points Chez's tables call letters and unicode61's strip as
  ;; marks: b, U+19B0, * would reach the index as b* (B9).
  (define (stripped-letter? c)
    (let ((n (char->integer c)))
      (or (<= #x19B0 n #x19C0) (= n #x19C8) (= n #x19C9) (= n #x1CF2) (= n #x1CF3))))

  ;; letter-or-digit? : Char -> Boolean
  ;; General category L* or N*, but for the stripped letters.
  (define (letter-or-digit? c)
    (and (memq (char-general-category c)
               '(Lu Ll Lt Lm Lo Nd Nl No))
         (not (stripped-letter? c))))

  ;; last-run : String -> Natural
  ;; The length of the last run of letters-or-digits characters in S.
  (define (last-run s)
    (let skip ((i (string-length s)))
      (cond ((= i 0) 0)
            ((letter-or-digit? (string-ref s (- i 1)))
             (let run ((j i))
               (if (and (> j 0) (letter-or-digit? (string-ref s (- j 1))))
                   (run (- j 1))
                   (- i j))))
            (else (skip (- i 1))))))

  ;; runs : String -> Natural
  ;; How many runs of letters-or-digits characters S holds.
  (define (runs s)
    (let ((n (string-length s)))
      (let loop ((i 0) (in? #f) (k 0))
        (cond ((= i n) k)
              ((letter-or-digit? (string-ref s i)) (loop (+ i 1) #t (if in? k (+ k 1))))
              (else (loop (+ i 1) #f k))))))

  ;; has-nul? : String -> Boolean
  (define (has-nul? s)
    (let ((n (string-length s)))
      (let loop ((i 0))
        (and (< i n) (or (char=? (string-ref s i) #\x0) (loop (+ i 1)))))))

  ;; scan : String -> (Listof Term)
  ;; Every term as written, repeats and all, an empty one dropped.
  (define (scan s)
    (let ((n (string-length s)))
      (define (word-term start end)
        ;; the word S[start,end): a prefix if it ends in *
        (cond ((= start end) '())
              ((char=? (string-ref s (- end 1)) #\*)
               (if (= (- end 1) start)
                   '()
                   (list (cons 'prefix (substring s start (- end 1))))))
              (else (list (cons 'word (substring s start end))))))
      (let loop ((i 0) (start 0) (acc '()))
        ;; start: where the current word began; i: the next character
        (cond
          ((= i n) (reverse (append (reverse (word-term start i)) acc)))
          ((char-whitespace? (string-ref s i))
           (loop (+ i 1) (+ i 1) (append (reverse (word-term start i)) acc)))
          ((char=? (string-ref s i) #\")
           (let* ((acc (append (reverse (word-term start i)) acc))
                  (close (let find ((j (+ i 1)))
                           (cond ((= j n) n) ((char=? (string-ref s j) #\") j) (else (find (+ j 1))))))
                  (text (substring s (+ i 1) close))
                  (after (if (< close n) (+ close 1) n))
                  (star? (and (< close n) (< after n) (char=? (string-ref s after) #\*)))
                  (next (if star? (+ after 1) after)))
             (loop next next
                   (cond ((= (string-length text) 0) acc)
                         (star? (cons (cons 'prefix text) acc))
                         (else (cons (cons 'phrase text) acc))))))
          (else (loop (+ i 1) start acc))))))

  ;; dedupe : (Listof Term) -> (Listof Term)     first-seen order
  (define (dedupe terms)
    (let loop ((ts terms) (seen '()))
      (cond ((null? ts) (reverse seen))
            ((exists (lambda (t) (and (eq? (car t) (caar ts)) (string=? (cdr t) (cdar ts)))) seen)
             (loop (cdr ts) seen))
            (else (loop (cdr ts) (cons (car ts) seen))))))

  ;; parse-query : Any -> (U (Listof Term) 'invalid)
  ;; A request's q as terms, or 'invalid: no string; 0 or over query-cap
  ;; characters (counted before any is read); a U+0000; no term; over
  ;; query-term-cap terms once repeats are dropped; over query-word-cap
  ;; words in all, a word a run of letters or digits, counted over those
  ;; terms; over query-prefix-cap prefix terms; a prefix whose last run of
  ;; letters or digits is under prefix-floor. Outside a phrase terms split
  ;; on white space; a quote ends the word and opens a phrase to the next
  ;; quote or the end; a word ending in * is a prefix; a * right after a
  ;; phrase's closing quote makes it one. Never raises.
  (define (parse-query q)
    (if (and (string? q)
             (<= 1 (string-length q) query-cap)
             (not (has-nul? q)))
        (let* ((terms (dedupe (scan q)))
               (prefixes (filter (lambda (t) (eq? (car t) 'prefix)) terms)))
          (if (and (pair? terms)
                   (<= (length terms) query-term-cap)
                   (<= (fold-left (lambda (k t) (+ k (runs (cdr t)))) 0 terms) query-word-cap)
                   (<= (length prefixes) query-prefix-cap)
                   (for-all (lambda (t) (>= (last-run (cdr t)) prefix-floor)) prefixes))
              terms
              'invalid))
        'invalid))

  ;; quoted : String -> String     S in double quotes, each inside doubled
  (define (quoted s)
    (string-append
     "\""
     (apply string-append
            (map (lambda (c) (if (char=? c #\") "\"\"" (string c))) (string->list s)))
     "\""))

  ;; match-text : String (Listof Term) -> String
  ;; The owner's hex and the terms as an FTS5 match: each term in quotes, a
  ;; quote in it doubled, a prefix with * after its closing quote.
  (define (match-text hex terms)
    (string-append
     "owner : \"" hex "\" AND {title body tags props} : ("
     (let loop ((ts terms) (out ""))
       (if (null? ts)
           out
           (loop (cdr ts)
                 (string-append out (if (string=? out "") "" " ")
                                (quoted (cdar ts))
                                (if (eq? (caar ts) 'prefix) "*" "")))))
     ")"))
  )
