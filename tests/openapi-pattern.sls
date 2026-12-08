#!r6rs
;;; (openapi-pattern): a schema's `pattern` matched against a string, for
;;; (openapi-check) (slice 13). Chez has no regular expressions; chez-srfi,
;;; which the suites already have for SRFI-64, has SRFI 115, whose patterns
;;; are s-expressions (SREs). This turns a pattern's text into one and asks
;;; SRFI 115. Test-only: it lives in tests/. Pure.
;;;
;;; The forms the description's patterns use, and no more:
;;;
;;;   ^  $               the start and the end of the string
;;;   a                  a character, itself
;;;   \c                 C itself, where C is no letter and no digit
;;;   [a-z0-9_-]         a class: characters and ranges; a - first or last
;;;                      is itself
;;;   ( | )              a group, and alternatives
;;;   *  +  ?  {n}  {m,n}  {m,}     counts
;;;
;;; Anything else raises: a class that starts with ^, a group that starts
;;; with ?, a dot, \d and its kin, a count after a count (a lazy one). A
;;; form this does not know must fail a test, not pass as a character.
;;; These forms mean the same in ECMA-262, which OpenAPI names, and here.
;;; As there, a pattern matches anywhere in the string unless ^ and $ hold
;;; it to the ends.
(library (openapi-pattern)
  (export pattern->sre pattern-matches?)
  (import (rnrs)
          (only (srfi :115) regexp regexp-search))

  (define (bad text what) (error 'pattern->sre what text))

  ;; pattern->sre : String -> Sre
  ;; PATTERN as SRFI 115 reads it. Raises on a form outside the list above.
  (define (pattern->sre text)
    (define n (string-length text))
    (define (at i) (and (< i n) (string-ref text i)))
    (define (digit? c) (and c (char<=? #\0 c #\9)))
    (define (word? c) (or (char-alphabetic? c) (char-numeric? c)))

    ;; number : Natural -> (Values (U Natural #f) Natural)     the digits at I, and the place after
    (define (number i)
      (let loop ((j i) (v #f))
        (if (digit? (at j))
            (loop (+ j 1) (+ (* 10 (or v 0)) (- (char->integer (at j)) 48)))
            (values v j))))

    ;; escaped : Natural -> Char     the character a \ at I - 1 names
    (define (escaped i)
      (let ((c (at i)))
        (cond ((not c) (bad text "a \\ at the end"))
              ((word? c) (bad text "a \\ before a letter or a digit"))
              (else c))))

    ;; class : Natural -> (Values Sre Natural)     the class whose [ is at I - 1
    (define (class i)
      (when (eqv? (at i) #\^) (bad text "a class that starts with ^"))
      (let loop ((j i) (acc '()))
        (let ((c (at j)))
          (cond ((not c) (bad text "a class with no ]"))
                ((char=? c #\])
                 (when (null? acc) (bad text "an empty class"))
                 (values (cons 'or (reverse acc)) (+ j 1)))
                ((char=? c #\[) (bad text "a [ in a class"))
                (else
                 (let-values (((lo k) (if (char=? c #\\) (values (escaped (+ j 1)) (+ j 2)) (values c (+ j 1)))))
                   (if (and (eqv? (at k) #\-) (at (+ k 1)) (not (char=? (at (+ k 1)) #\])))
                       (let-values (((hi k2) (if (char=? (at (+ k 1)) #\\)
                                                 (values (escaped (+ k 2)) (+ k 3))
                                                 (values (at (+ k 1)) (+ k 2)))))
                         (when (char>? lo hi) (bad text "a range that runs backwards"))
                         (loop k2 (cons (list '/ lo hi) acc)))
                       (loop k (cons lo acc)))))))))

    ;; counted : Sre Natural -> (Values Sre Natural)     ATOM under the count at I, if one is there
    (define (counted atom i)
      (let-values (((sre j)
                    (case (at i)
                      ((#\*) (values (list '* atom) (+ i 1)))
                      ((#\+) (values (list '+ atom) (+ i 1)))
                      ((#\?) (values (list '? atom) (+ i 1)))
                      ((#\{)
                       (let-values (((lo j) (number (+ i 1))))
                         (unless lo (bad text "a { with no number"))
                         (cond ((eqv? (at j) #\}) (values (list '= lo atom) (+ j 1)))
                               ((eqv? (at j) #\,)
                                (let-values (((hi k) (number (+ j 1))))
                                  (unless (eqv? (at k) #\}) (bad text "a count with no }"))
                                  (when (and hi (< hi lo)) (bad text "a count that runs backwards"))
                                  (values (if hi (list '** lo hi atom) (list '>= lo atom)) (+ k 1))))
                               (else (bad text "a count with no }")))))
                      (else (values atom i)))))
        (when (and (> j i) (memv (at j) '(#\* #\+ #\? #\{))) (bad text "a count after a count"))
        (values sre j)))

    ;; sequence : Natural -> (Values Sre Natural)     up to a | or a ) or the end
    (define (sequence i)
      (let loop ((j i) (acc '()))
        (let ((c (at j)))
          (cond ((or (not c) (char=? c #\|) (char=? c #\))) (values (cons ': (reverse acc)) j))
                ((char=? c #\^) (loop (+ j 1) (cons 'bos acc)))
                ((char=? c #\$) (loop (+ j 1) (cons 'eos acc)))
                ((memv c '(#\* #\+ #\? #\{ #\})) (bad text "a count with nothing to count"))
                ((memv c '(#\. #\])) (bad text "a form this does not know"))
                (else
                 (let-values (((atom k)
                               (cond ((char=? c #\()
                                      (when (eqv? (at (+ j 1)) #\?) (bad text "a group that starts with ?"))
                                      (let-values (((inner k) (alternatives (+ j 1))))
                                        (unless (eqv? (at k) #\)) (bad text "a group with no )"))
                                        (values inner (+ k 1))))
                                     ((char=? c #\[) (class (+ j 1)))
                                     ((char=? c #\\) (values (escaped (+ j 1)) (+ j 2)))
                                     (else (values c (+ j 1))))))
                   (let-values (((sre k2) (counted atom k)))
                     (loop k2 (cons sre acc)))))))))

    ;; alternatives : Natural -> (Values Sre Natural)
    (define (alternatives i)
      (let loop ((j i) (acc '()))
        (let-values (((s k) (sequence j)))
          (if (eqv? (at k) #\|)
              (loop (+ k 1) (cons s acc))
              (values (if (null? acc) s (cons 'or (reverse (cons s acc)))) k)))))

    (let-values (((sre k) (alternatives 0)))
      (unless (= k n) (bad text "a ) with no ("))
      sre))

  ;; pattern-matches? : String String -> Boolean
  ;; Whether PATTERN matches somewhere in S. Raises as pattern->sre does.
  (define (pattern-matches? text s)
    (and (regexp-search (regexp (pattern->sre text)) s) #t))
)
