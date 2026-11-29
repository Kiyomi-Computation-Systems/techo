#!r6rs
;; addkey.sps PATH : a key for A (1) and for B (2), as fill.sps adds them.
(import (rnrs) (chez-sqlite3) (techo db) (sp))
(define p (cadr (command-line)))
(define db (open-techo-db p 'read-write))
(show "key A " (add-key! db (make-id 1 0) 1))
(show "key B " (add-key! db (make-id 2 0) 2))
(close-database! db)
