#!r6rs
;; Spike 9a item 5: can VACUUM INTO run inside a transaction, as a doorway
;; job would have it? And does the doorway's handle refuse it?
;;   intx.sps DB OUT
(import (rnrs) (chez-sqlite3) (techo db) (techo migrations) (s9))
(define p (cadr (command-line))) (define out (caddr (command-line)))
(when (file-exists? out) (delete-file out))
(define db (open-techo-db p 'read-only))
(execute! db "BEGIN")
(query-row db "SELECT user_version FROM pragma_user_version")
(show "VACUUM INTO inside BEGIN: " (guard (e (#t (list 'raised (condition-message e)))) (execute! db "VACUUM INTO ?" out) 'ok))
(execute! db "ROLLBACK")
(close-database! db)
(show "forbidden-statement? \"VACUUM INTO 'x'\": " (forbidden-statement? "VACUUM INTO 'x'"))
