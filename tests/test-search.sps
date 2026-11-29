#!r6rs
;;; The search suite: slice 7b's (techo search). All pure.
;;;
;;;   the caps          256 and 257 characters, 10 and 11 terms, 16 and 17
;;;                     words in all, 1 and 2 prefixes, a prefix's floor 1
;;;                     and 2
;;;   the grammar       words, phrases, prefixes, repeats, separators, an
;;;                     unclosed phrase, a lone *, punctuation
;;;   match-text        its exact text, and a quote doubled
;;;   the generator     thousands of strings over a hostile alphabet: parse-query
;;;                     never raises, and an accepted query's match-text is
;;;                     balanced
;;;   the rules         no export is a name (rnrs) or (chezscheme) exports
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) library-exports)
        (techo-testing)
        (techo search))

(define runner (test-runner-simple))
(test-runner-current runner)
(test-begin "search")

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; parse : Any -> (U (Listof Term) 'invalid (List 'raised String))
(define (parse x) (attempt (lambda () (parse-query x))))

;; ch : Natural -> String     the one character with code point N
(define (ch n) (string (integer->char n)))

;; join : (Listof String) String -> String
(define (join parts sep)
  (if (null? parts)
      ""
      (apply string-append (car parts) (map (lambda (p) (string-append sep p)) (cdr parts)))))

;; words-n : Natural -> (Listof String)     w1 .. wN
(define (words-n n)
  (let loop ((i n) (acc '()))
    (if (= i 0) acc (loop (- i 1) (cons (string-append "w" (number->string i)) acc)))))

(define dq "\"")

;;; The constants

(test-equal "constants: the pinned numbers"
  '(256 10 16 1 2 240 80 16384)
  (list query-cap query-term-cap query-word-cap query-prefix-cap prefix-floor excerpt-cap
        excerpt-lead excerpt-body-cap))

;;; Words, phrases, prefixes

(test-equal "a word" '((word . "work")) (parse "work"))
(test-equal "two words, in order" '((word . "a") (word . "b")) (parse "a b"))
(test-equal "a tab and U+3000 separate" '((word . "a") (word . "b") (word . "c"))
  (parse (string-append "a\tb" (ch #x3000) "c")))
(test-equal "leading and trailing white space is nothing" '((word . "a")) (parse "  a \n"))
(test-equal "a phrase" '((phrase . "a b")) (parse "\"a b\""))
(test-equal "a phrase keeps its inner spaces" '((phrase . "a  b")) (parse "\"a  b\""))
(test-equal "a quote ends the word and opens a phrase"
  '((word . "ab") (phrase . "cd") (word . "ef"))
  (parse "ab\"cd\"ef"))
(test-equal "an unclosed phrase runs to the end" '((word . "x") (phrase . "a b c"))
  (parse "x \"a b c"))
(test-equal "an empty phrase is no term" '((word . "a") (word . "b")) (parse "a \"\" b\"\""))
(test-equal "an empty phrase alone is no term at all" 'invalid (parse "\"\""))
(test-equal "an empty phrase with a star is no term" 'invalid (parse "\"\"*"))
(test-equal "a prefix" '((prefix . "wor")) (parse "wor*"))
(test-equal "a phrase prefix" '((prefix . "a bc")) (parse "\"a bc\"*"))
(test-equal "\"a b\"* is refused: its last word is 1 long" 'invalid (parse "\"a b\"*"))
(test-equal "a star not after a closing quote is part of the next word"
  '((phrase . "a b") (word . "c"))
  (parse "\"a b\" c"))
(test-equal "a star alone is no term" 'invalid (parse "*"))
(test-equal "a star alone beside a word is no term" '((word . "ab")) (parse "ab *"))
(test-equal "a star inside a word stays in it" '((word . "a*b")) (parse "a*b"))
(test-equal "only the last star is the prefix mark" '((prefix . "ab*")) (parse "ab**"))
(test-equal "punctuation-only words stay terms" '((word . "--") (word . "()") (word . ":"))
  (parse "-- () :"))
(test-equal "SQLite's operators are words" '((word . "AND") (word . "NEAR") (word . "NOT"))
  (parse "AND NEAR NOT"))
(test-equal "full-width and accented are not folded" '((word . "caf\x00E9;") (word . "\xFF57;\xFF4F;"))
  (parse "caf\x00E9; \xFF57;\xFF4F;"))
(test-equal "CJK prefix is taken" (list (cons 'prefix "\x65E5;\x672C;")) (parse "\x65E5;\x672C;*"))
(test-equal "a quote right after a phrase ends it, and what follows is a new word"
  '((phrase . "a") (word . "b"))
  (parse "\"a\"b"))

;;; Repeats

(test-equal "a repeat is dropped, first-seen order kept"
  '((word . "b") (word . "a") (word . "c"))
  (parse "b a b c a"))
(test-equal "a word and a phrase of the same text are two terms"
  '((word . "a") (phrase . "a"))
  (parse "a \"a\""))
(test-equal "a repeated prefix is one" '((prefix . "ab")) (parse "ab* ab*"))
(test-equal "a word and its prefix are two terms" '((word . "ab") (prefix . "ab")) (parse "ab ab*"))

;;; The caps

(test-equal "256 characters is taken" (list (cons 'word (make-string 256 #\a)))
  (parse (make-string 256 #\a)))
(test-equal "257 characters is refused" 'invalid (parse (make-string 257 #\a)))
(test-equal "an astral character counts as one" (list (cons 'word (make-string 256 (integer->char #x1F600))))
  (parse (make-string 256 (integer->char #x1F600))))
(test-equal "the empty string is refused" 'invalid (parse ""))
(test-equal "white space only is refused" 'invalid (parse " \t "))
(test-equal "ten terms are taken" 10 (attempt (lambda () (length (parse-query (join (words-n 10) " "))))))
(test-equal "eleven terms are refused" 'invalid (parse (join (words-n 11) " ")))
(test-equal "eleven written, ten distinct, is taken" 10
  (attempt (lambda () (length (parse-query (string-append (join (words-n 10) " ") " w1"))))))
(test-equal "eleven distinct with a phrase among them is refused" 'invalid
  (parse (string-append (join (words-n 10) " ") " \"w 1\"")))
(test-equal "one prefix is taken" '((prefix . "ab")) (parse "ab*"))
(test-equal "two prefixes are refused" 'invalid (parse "ab* cd*"))
(test-equal "a prefix and a phrase prefix are two prefixes" 'invalid (parse "ab* \"c d\"*"))
(test-equal "one prefix among nine words is taken" 10
  (attempt (lambda () (length (parse-query (string-append (join (words-n 9) " ") " ab*"))))))
(test-equal "a prefix of 1 is refused" 'invalid (parse "a*"))
(test-equal "a prefix of 2 is taken" '((prefix . "ab")) (parse "ab*"))
(test-equal "a prefix of 1 beside other terms is refused" 'invalid (parse "work a*"))
(test-equal "a prefix of one letter and a mark is refused (a, U+0903, *)" 'invalid
  (parse (string-append "a" (ch #x0903) "*")))
;; A non-spacing mark (Mn) is no letter either: FTS5 reads a, U+0301, * as a*.
(test-equal "a prefix of one letter and a non-spacing mark is refused (a, U+0301, *)" 'invalid
  (parse (string-append "a" (ch #x0301) "*")))
;; Twenty-one code points are letters to Chez and marks to unicode61 (B9):
;; U+19B0 to U+19C0, U+19C8, U+19C9, U+1CF2 and U+1CF3. Each ends a run.
(test-equal "a prefix of one letter and a code point unicode61 strips is refused, for each of the 21"
  '()
  (attempt (lambda ()
             (filter (lambda (n) (not (eq? 'invalid (parse-query (string #\b (integer->char n) #\*)))))
                     (append (let loop ((n #x19B0) (acc '())) (if (> n #x19C0) (reverse acc) (loop (+ n 1) (cons n acc))))
                             '(#x19C8 #x19C9 #x1CF2 #x1CF3))))))
(test-equal "their neighbours U+19C1 and U+19C7 are letters still"
  (list (list (cons 'prefix (string #\b (integer->char #x19C1)))) (list (cons 'prefix (string #\b (integer->char #x19C7)))))
  (attempt (lambda () (list (parse-query (string #\b (integer->char #x19C1) #\*))
                            (parse-query (string #\b (integer->char #x19C7) #\*))))))
(test-equal "a prefix of two letters and a mark is taken"
  (list (cons 'prefix (string-append "ab" (ch #x0903))))
  (parse (string-append "ab" (ch #x0903) "*")))
(test-equal "the last run counts: ab-c* is refused" 'invalid (parse "ab-c*"))
(test-equal "the last run counts: a-bc* is taken" '((prefix . "a-bc")) (parse "a-bc*"))
(test-equal "digits count" '((prefix . "12")) (parse "12*"))
(test-equal "a prefix of punctuation is refused" 'invalid (parse "--*"))
(test-equal "a phrase prefix's last run counts" 'invalid (parse "\"ab c\"*"))
(test-equal "a phrase prefix's last run, taken" '((prefix . "a bc")) (parse "\"a bc\"*"))

;; The words in all (E2): each term's runs of letters or digits, by the
;; prefix floor's own rule, summed over the terms once repeats are dropped.

;; phrase-of : (Listof String) -> String     the words as one quoted phrase
(define (phrase-of ws) (string-append dq (join ws " ") dq))

;; v-words : Natural -> (Listof String)     v1 .. vN, apart from words-n's
(define (v-words n) (map (lambda (w) (string-append "v" (substring w 1 (string-length w)))) (words-n n)))

(test-equal "a phrase of 16 words is taken" (list (cons 'phrase (join (words-n 16) " ")))
  (parse (phrase-of (words-n 16))))
(test-equal "a phrase of 17 words is refused" 'invalid (parse (phrase-of (words-n 17))))
(test-equal "a word and a phrase of 15 is 16 words, taken; of 16 is 17, refused" '(2 invalid)
  (attempt (lambda () (list (length (parse-query (string-append "x " (phrase-of (words-n 15)))))
                            (parse-query (string-append "x " (phrase-of (words-n 16))))))))
(test-equal "ten terms that sum to 16 words are taken: nine words and a phrase of 7" 10
  (attempt (lambda () (length (parse-query (string-append (join (words-n 9) " ") " " (phrase-of (v-words 7))))))))
(test-equal "ten terms that sum to 17 words are refused: nine words and a phrase of 8" 'invalid
  (parse (string-append (join (words-n 9) " ") " " (phrase-of (v-words 8)))))
(test-equal "a word's runs count: one word of 16 runs is taken, of 17 refused" '(1 invalid)
  (attempt (lambda () (list (length (parse-query (join (words-n 16) "-")))
                            (parse-query (join (words-n 17) "-"))))))
(test-equal "a prefix counts its runs: a phrase prefix of 16 words is taken, of 17 refused" '(prefix invalid)
  (attempt (lambda () (list (caar (parse-query (string-append (phrase-of (words-n 16)) "*")))
                            (parse-query (string-append (phrase-of (words-n 17)) "*"))))))
(test-equal "a prefix beside a phrase: 15 and ab* is 16, taken; 16 and ab* is 17, refused" '(2 invalid)
  (attempt (lambda () (list (length (parse-query (string-append (phrase-of (words-n 15)) " ab*")))
                            (parse-query (string-append (phrase-of (words-n 16)) " ab*"))))))
(test-equal "a term with no run counts zero: a phrase of 16, ++ and an emoji is taken" 3
  (attempt (lambda () (length (parse-query (string-append (phrase-of (words-n 16)) " ++ " (ch #x1F600)))))))
(test-equal "a repeat is dropped before the count: a phrase of 16 twice is taken" 1
  (attempt (lambda () (length (parse-query (string-append (phrase-of (words-n 16)) " " (phrase-of (words-n 16))))))))
(test-equal "a word and its prefix are two terms, so two words: 14, ab and ab* is 16, taken; 15 refused" '(3 invalid)
  (attempt (lambda () (list (length (parse-query (string-append (phrase-of (words-n 14)) " ab ab*")))
                            (parse-query (string-append (phrase-of (words-n 15)) " ab ab*"))))))
(test-equal "a mark ends a run, as the floor's rule has it: a, U+0301, b is two words beside 15, refused; beside 14, taken" '(invalid 2)
  (attempt (lambda () (list (parse-query (string-append (phrase-of (words-n 15)) " a" (ch #x0301) "b"))
                            (length (parse-query (string-append (phrase-of (words-n 14)) " a" (ch #x0301) "b")))))))
(test-equal "a run of CJK is one word: a phrase of 15 and 日本語 is taken" 2
  (attempt (lambda () (length (parse-query (string-append (phrase-of (words-n 15)) " \x65E5;\x672C;\x8A9E;"))))))

;;; Not a string, and NUL

(test-equal "not a string: #f" 'invalid (parse #f))
(test-equal "not a string: a number" 'invalid (parse 5))
(test-equal "not a string: a symbol" 'invalid (parse 'work))
(test-equal "not a string: a bytevector" 'invalid (parse (string->utf8 "work")))
(test-equal "not a string: a list of strings" 'invalid (parse '("work")))
(test-equal "NUL alone" 'invalid (parse (ch 0)))
(test-equal "NUL in a word" 'invalid (parse (string-append "a" (ch 0) "b")))
(test-equal "NUL at the end" 'invalid (parse (string-append "ab" (ch 0))))
(test-equal "NUL in a phrase" 'invalid (parse (string-append "\"a" (ch 0) "b\"")))
(test-equal "NUL in an unclosed phrase" 'invalid (parse (string-append "x \"a" (ch 0))))
(test-equal "NUL after the 256th character is refused as too long" 'invalid
  (parse (string-append (make-string 256 #\a) (ch 0))))
(test-equal "NUL as the 256th character" 'invalid
  (parse (string-append (make-string 255 #\a) (ch 0))))
(test-equal "NUL beside a valid prefix" 'invalid (parse (string-append "ab* " (ch 0))))

;;; match-text

(define hex "00ff10ab")

(test-equal "match-text: the exact text"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"work\")"
  (attempt (lambda () (match-text hex '((word . "work"))))))
(test-equal "match-text: several terms, a phrase and a prefix"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"work\" \"a b\" \"cd\"*)"
  (attempt (lambda () (match-text hex '((word . "work") (phrase . "a b") (prefix . "cd"))))))
(test-equal "match-text: a quote inside a term is doubled"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"a\"\"b\")"
  (attempt (lambda () (match-text hex (list (cons 'word "a\"b"))))))
(test-equal "match-text: every quote doubled, in a prefix"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"\"\"x\"\"\"*)"
  (attempt (lambda () (match-text hex (list (cons 'prefix "\"x\""))))))
(test-equal "match-text: syntax characters stay inside the quotes"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"a:b (c) ^ - + NEAR\")"
  (attempt (lambda () (match-text hex (list (cons 'phrase "a:b (c) ^ - + NEAR"))))))
(test-equal "match-text: what parse-query gives, end to end"
  "owner : \"00ff10ab\" AND {title body tags props} : (\"a\" \"b c\" \"de\"*)"
  (attempt (lambda () (match-text hex (parse-query "a \"b c\" de*")))))

;;; The generator: hostile strings

;; The alphabet's pieces, joined at random.
(define pieces
  (vector (ch 0) "\"" "*" "(" ")" ":" "{" "}" "^" "+" "-" "NEAR" "AND" "OR" "NOT" " " "\t"
          (ch #x3000) (ch #x0301) (ch #xFFFD) (ch #x1F600) "a" "b" "ab" "x1" "\x65E5;" "\"*"
          (ch #x0903) "\n"))

;; lcg : Natural -> Natural     a linear congruential step, kept small
(define (lcg s) (mod (+ (* s 1103515245) 12345) 2147483648))

;; generate : Natural Natural -> (Listof String)
;; N strings of 1 to 40 pieces, from the seed.
(define (generate n seed)
  (let loop ((i 0) (s seed) (acc '()))
    (if (= i n)
        (reverse acc)
        (let* ((s1 (lcg s))
               (len (+ 1 (mod (div s1 65536) 40))))
          (let build ((k 0) (s s1) (parts '()))
            (if (= k len)
                (loop (+ i 1) s (cons (apply string-append parts) acc))
                (let ((s2 (lcg s)))
                  (build (+ k 1) s2
                         (cons (vector-ref pieces (mod (div s2 65536) (vector-length pieces)))
                               parts)))))))))

;; skeleton : String
(define skeleton (string-append "owner : \"" hex "\" AND {title body tags props} : ("))

;; balanced? : String -> Boolean
;; The text starts with the skeleton and ends with ), and between them each
;; quoted run is closed, a quote inside it is doubled, and outside the runs
;; are only single spaces and a * right after a closing quote.
(define (balanced? t)
  (let ((n (string-length t)) (k (string-length skeleton)))
    (and (> n k)
         (string=? (substring t 0 k) skeleton)
         (char=? (string-ref t (- n 1)) #\))
         (let loop ((i k) (in? #f) (after-close? #f))
           (cond
             ((= i (- n 1)) (not in?))
             (in?
              (let ((c (string-ref t i)))
                (cond ((not (char=? c #\")) (loop (+ i 1) #t #f))
                      ((and (< (+ i 1) (- n 1)) (char=? (string-ref t (+ i 1)) #\"))
                       (loop (+ i 2) #t #f))
                      (else (loop (+ i 1) #f #t)))))
             (else
              (let ((c (string-ref t i)))
                (cond ((char=? c #\") (loop (+ i 1) #t #f))
                      ((and (char=? c #\*) after-close?) (loop (+ i 1) #f #f))
                      ((and (char=? c #\space) (> i k) (< i (- n 2))) (loop (+ i 1) #f #f))
                      (else #f)))))))))

;; judged : String -> Symbol
;; 'refused, 'balanced, 'unbalanced, or 'raised, for the query.
(define (judged s)
  (guard (e (#t 'raised))
    (let ((r (parse-query s)))
      (cond ((eq? r 'invalid) 'refused)
            ((balanced? (match-text hex r)) 'balanced)
            (else 'unbalanced)))))

(define generated (generate 4000 20261128))

(test-equal "the generator: 4000 strings, none raises, no accepted one unbalanced"
  '(0 0)
  (attempt (lambda ()
             (let ((verdicts (map judged generated)))
               (list (length (filter (lambda (v) (eq? v 'raised)) verdicts))
                     (length (filter (lambda (v) (eq? v 'unbalanced)) verdicts)))))))

(test-equal "the generator: it reaches both refused and balanced, and NUL"
  '(#t #t #t)
  (attempt (lambda ()
             (let ((verdicts (map judged generated)))
               (list (and (memq 'refused verdicts) #t)
                     (and (memq 'balanced verdicts) #t)
                     (and (exists (lambda (s) (exists (lambda (c) (char=? c #\x0)) (string->list s)))
                                  generated)
                          #t))))))

(test-equal "balanced?: it sees a lone quote" #f
  (balanced? (string-append skeleton "\"a)")))
(test-equal "balanced?: it sees an undoubled quote" #f
  (balanced? (string-append skeleton "\"a\"b\")")))
(test-equal "balanced?: it sees a stray character outside" #f
  (balanced? (string-append skeleton "\"a\" b)")))

;;; The rules

(test-equal "no export is a name (rnrs) or (chezscheme) exports"
  '()
  (attempt (lambda ()
             (let ((taken (append (library-exports '(rnrs)) (library-exports '(chezscheme)))))
               (filter (lambda (name) (memq name taken)) (library-exports '(techo search)))))))

(test-equal "names: exactly the pinned interface"
  '(excerpt-body-cap excerpt-cap excerpt-lead match-text parse-query prefix-floor query-cap
    query-prefix-cap query-term-cap query-word-cap)
  (attempt (lambda ()
             (list-sort (lambda (a b) (string<? (symbol->string a) (symbol->string b)))
                        (library-exports '(techo search))))))

(test-end "search")

(exit (suite-exit-status runner))
