#!r6rs
;; Spike 7c item 4b: how wide is the window between the handle's cancelled
;; check and SQLite's clear of the interrupt flag? The prototype's
;; before-step hook stamps the time just after the check; the extension's
;; statement trace stamps the time just after the clear (SQLITE_TRACE_STMT
;; runs inside the step, after it). Same clock (CLOCK_MONOTONIC), checked.
(import (rnrs) (only (chezscheme) unbox)
        (sp) (ext) (chez-sqlite3) (techo doorway) (techo migrations) (techo transaction)
        (techo node-store) (techo search) (only (techo store) key-by-hash account-by-id)
        (only (chez-sodium) blake2b))
(define p (cadr (command-line)))
(define latest (latest-version migrations))
(define A (make-id 1 0))
(define hash (blake2b (string->utf8 (string-downcase (key-token 1))) 32))
(define b (open-r-ext p))
(define offset (let* ((a (now-us)) (c (spike-now-us)) (b2 (now-us))) (- (div (+ a b2) 2) c)))
(show "sqlite " (sqlite-version) " | clock offset scheme-C " offset " us (subtracted)")
(define stamps '())
(proto-set! 'before-step (lambda () (set! stamps (cons (now-us) stamps))))
(define (measure label prefix call-index job)
  (let loop ((i 0) (acc '()))
    (if (= i 2000)
        (show label ": check -> clear us " (summarize acc))
        (begin
          (set! stamps '())
          (spike-watch prefix)
          (let-values (((s c) (read-start latest))) (run-job! read-step s (make-job-shell b (make-read-cell)) job))
          (let ((check (list-ref (reverse stamps) call-index)) (clear (spike-watch-us)))
            (loop (+ i 1) (if (> i 50) (cons (+ (- clear check) offset) acc) acc)))))))
(define (search tx state) (key-by-hash tx hash) (account-by-id tx A)
  (length (search-page tx A (match-text (hex A) (list (cons 'word "baaa"))) state #f 'any '() #f 101)))
(measure "key-by-hash (1st call)" "SELECT id, account" 0 (lambda (tx) (search tx "trashed")))
(measure "the search statement, 31 parameters (3rd call)" "SELECT n.id" 2 (lambda (tx) (search tx "trashed")))
(measure "a per-row tags read (4th call)" "SELECT tag FROM node_tags" 3 (lambda (tx) (search tx "active")))
(measure "SELECT 1" "SELECT 1" 0 (lambda (tx) (tx-query-row tx "SELECT 1")))
