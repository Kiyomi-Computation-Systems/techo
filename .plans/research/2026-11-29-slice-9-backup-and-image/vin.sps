#!r6rs
;; Spike 9a: one VACUUM INTO from a read-only open-techo-db connection, timed.
;;   vin.sps SRC OUT
(import (rnrs) (chez-sqlite3) (techo db) (s9))
(define src (cadr (command-line))) (define out (caddr (command-line)))
(define db (open-techo-db src 'read-only))
(show "sqlite " (vector-ref (query-row db "SELECT sqlite_version()") 0))
(let ((t (tms (guard (e (#t (list 'raised (condition-message e) (if (sqlite-error? e) (sqlite-error-extended-code e) '-)))) (execute! db "VACUUM INTO ?" out) 'ok))))
  (show "vacuum into " out ": " (cdr t) " in " (car t) " ms"))
(close-database! db)
