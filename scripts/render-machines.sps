#!r6rs
;;; Prints one machines document to standard output. With no argument, the
;;; text (machines-document) renders from the migrate tables, for
;;; .plans/machines/migrate.md; with `doorway`, the text (doorway-document)
;;; renders from the doorway's three tables, for .plans/machines/doorway.md;
;;; with `key`, (key-document) renders D5's table, for .plans/machines/key.md;
;;; with `login`, (login-document) renders L1's table, for
;;; .plans/machines/login.md; with `write`, (write-document) renders slice 4's
;;; D5 table, for .plans/machines/write.md; with `lifecycle`,
;;; (lifecycle-document) renders slice 4b's table, for
;;; .plans/machines/lifecycle.md; with `task`, (task-document) renders slice
;;; 6's task table, for .plans/machines/task.md; with `read-cell`,
;;; (read-cell-document) renders slice 7c's read cell, for
;;; .plans/machines/read-cell.md; with `restore`, (restore-document) renders
;;; slice 9a's restore table, for .plans/machines/restore.md; with `health`,
;;; (health-document) renders slice 9b's health table, for
;;; .plans/machines/health.md; with `request`, (request-document) renders
;;; slice 10's request table, for .plans/machines/request.md. `make machines`
;;; writes the files, and tests/test-migrations.sps, tests/test-transaction.sps,
;;; tests/test-keys.sps, tests/test-login.sps, tests/test-nodes.sps,
;;; tests/test-tasks.sps, tests/test-read-cell.sps,
;;; tests/test-restore-steps.sps, tests/test-health-steps.sps and
;;; tests/test-request-id.sps hold each to its function.
(import (rnrs)
        (techo keys)
        (only (techo login) login-document)
        (only (techo nodes) write-document lifecycle-document)
        (only (techo tasks) task-document)
        (only (techo read-cell) read-cell-document)
        (only (techo restore-steps) restore-document)
        (only (techo health-steps) health-document)
        (only (techo request-id) request-document)
        (techo migrations)
        (techo transaction))

(define which (let ((args (cdr (command-line)))) (if (null? args) "migrate" (car args))))

(put-string (current-output-port)
            (cond ((string=? which "migrate") (machines-document))
                  ((string=? which "doorway") (doorway-document))
                  ((string=? which "key") (key-document))
                  ((string=? which "login") (login-document))
                  ((string=? which "write") (write-document))
                  ((string=? which "lifecycle") (lifecycle-document))
                  ((string=? which "task") (task-document))
                  ((string=? which "read-cell") (read-cell-document))
                  ((string=? which "restore") (restore-document))
                  ((string=? which "health") (health-document))
                  ((string=? which "request") (request-document))
                  (else (assertion-violation 'render-machines
                          "name `migrate`, `doorway`, `key`, `login`, `write`, `lifecycle`, `task`, `read-cell`, `restore`, `health` or `request`"
                          which))))
(flush-output-port (current-output-port))
