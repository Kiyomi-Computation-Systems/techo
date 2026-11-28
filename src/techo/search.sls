#!r6rs
;;; (techo search): slice 7b's search words, judged before any job. Pure: no
;;; database, no clock.
;;;
;;;   the caps       256 characters, 10 terms, 1 prefix, a prefix of 2 letters
;;;   parse-query    a request's q: its terms, or 'invalid
;;;   match-text     the terms as FTS5's match, the owner inside it
;;;
;;; Nothing here raises, and no condition carries a query.
(library (techo search)
  (export query-cap query-term-cap query-prefix-cap prefix-floor
          excerpt-read-cap excerpt-tokens excerpt-cap
          parse-query match-text)
  (import (rnrs))

  ;; query-cap : Natural
  ;; The most characters a q may hold, counted before any is read.
  (define query-cap 256)

  ;; query-term-cap : Natural
  ;; The most terms a q may hold, once repeats are dropped.
  (define query-term-cap 10)

  ;; query-prefix-cap : Natural
  ;; The most prefix terms a q may hold (until slice 7c).
  (define query-prefix-cap 1)

  ;; prefix-floor : Natural
  ;; The fewest letters or digits a prefix's last run must hold.
  (define prefix-floor 2)

  ;; excerpt-read-cap : Natural
  ;; The most bytes of a newest body an excerpt is read from.
  (define excerpt-read-cap 65536)

  ;; excerpt-tokens : Natural
  ;; The most tokens in an excerpt.
  (define excerpt-tokens 24)

  ;; excerpt-cap : Natural
  ;; The most characters in an excerpt.
  (define excerpt-cap 240)

  ;; Term = (Pair (U 'word 'phrase 'prefix) String)

  ;; letter-or-digit? : Char -> Boolean     general category L* or N*
  (define (letter-or-digit? c)
    (and (memq (char-general-category c)
               '(Lu Ll Lt Lm Lo Nd Nl No))
         #t))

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
  ;; query-term-cap terms once repeats are dropped; over query-prefix-cap
  ;; prefix terms; a prefix whose last run of letters or digits is under
  ;; prefix-floor. Outside a phrase terms split on white space; a quote ends
  ;; the word and opens a phrase to the next quote or the end; a word ending
  ;; in * is a prefix; a * right after a phrase's closing quote makes it one.
  ;; Never raises.
  (define (parse-query q)
    (if (and (string? q)
             (<= 1 (string-length q) query-cap)
             (not (has-nul? q)))
        (let* ((terms (dedupe (scan q)))
               (prefixes (filter (lambda (t) (eq? (car t) 'prefix)) terms)))
          (if (and (pair? terms)
                   (<= (length terms) query-term-cap)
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
