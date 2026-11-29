#!r6rs
;; Spike 7c: the searches whose cost and interrupt latency are measured.
;; A case is (label terms state kind tags after-key), TERMS as (techo
;; search)'s terms (built by hand, so the one-prefix cap can be lifted).
(library (cases)
  (export search-cases prefix-spellings prefix-distinct)
  (import (rnrs) (sp))
  (define (pfx s) (cons 'prefix s))
  (define (wd s) (cons 'word s))
  (define (ph s) (cons 'phrase s))
  (define prefix-spellings '("ba" "Ba" "bA" "BA" ".ba" "(ba" "-ba" "'ba" "_ba" "/ba"))
  (define prefix-distinct '("ba" "bb" "bc" "bd" "be" "bf" "bg" "bh" "bi" "bj"))
  (define (first-n l n) (if (or (= n 0) (null? l)) '() (cons (car l) (first-n (cdr l) (- n 1)))))
  (define ten-tags '("c0" "c1" "c2" "c3" "c4" "c5" "c6" "c7" "c8" "c9"))
  (define eight-phrases
    (map ph '("baaa baab" "baaa  baab" "baaa   baab" "baab baaa" "baab  baaa" "baaa baac" "baac baaa" "baab baac")))
  (define nine-baaa (map wd '("baaa" "Baaa" "BAAA" "baaa." ".baaa" "(baaa" "baaa)" "baaa," "baaa;")))
  ;; search-cases : -> (Listof Case)    'early names the 200th node of A
  (define (search-cases)
    (append
     (list
      (list "in caps: ba* active" (list (pfx "ba")) "active" #f '() #f)
      (list "in caps: ba* trashed (10 pass)" (list (pfx "ba")) "trashed" #f '() #f)
      (list "in caps: ba* kind=task (10 pass)" (list (pfx "ba")) "active" "task" '() #f)
      (list "in caps: ba* tag rare-tag (10 pass)" (list (pfx "ba")) "active" #f '("rare-tag") #f)
      (list "in caps: ba* ten tags none shares" (list (pfx "ba")) "active" #f ten-tags #f)
      (list "in caps: ba* deep page (after 200th)" (list (pfx "ba")) "active" #f '() 'early)
      (list "in caps: baaa active" (list (wd "baaa")) "active" #f '() #f)
      (list "in caps: baaa trashed (10 pass)" (list (wd "baaa")) "trashed" #f '() #f)
      (list "in caps: baaa ten tags none shares" (list (wd "baaa")) "active" #f ten-tags #f)
      (list "in caps: baaa deep page (after 200th)" (list (wd "baaa")) "active" #f '() 'early)
      (list "in caps: 8 two-word phrases, trashed" eight-phrases "trashed" #f '() #f)
      (list "in caps: phrase of 16 baaa, trashed" (list (ph (rep "baaa" 16))) "trashed" #f '() #f)
      (list "in caps: ba* + 9 spellings of baaa, trashed" (cons (pfx "ba") nine-baaa) "trashed" #f '() #f))
     (map (lambda (k) (list (string-append "lifted: " (number->string k) " distinct prefixes ba* bb* .., trashed")
                            (map pfx (first-n prefix-distinct k)) "trashed" #f '() #f))
          '(2 3 5 10))
     (map (lambda (k) (list (string-append "lifted: " (number->string k) " spellings of ba*, trashed")
                            (map pfx (first-n prefix-spellings k)) "trashed" #f '() #f))
          '(2 3 5 10))))
)
