#!r6rs
;;; (techo search-rebuild): the imperative shell of `techo search rebuild`
;;; (slice 7b's Q3, H5). techo.sps calls search-rebuild-command! and exits
;;; with what it answers.
;;;
;;; The command, in this order:
;;;   1. runs check-db, which opens the file read-only: a file it refuses is
;;;      never opened read-write (ADR-0012);
;;;   2. opens the file read-write and runs ONE write job, by the doorway's
;;;      table, as the server's write thread runs one (ADR-0013), so it
;;;      works beside a running server, whose writes wait for it and then
;;;      answer 503; then closes it, whatever happens. The job is the
;;;      store's rebuild-index!: the whole index again from its view, in
;;;      one transaction, on a connection open-techo-db made, so the pages
;;;      it frees are overwritten (secure_delete). With every other
;;;      connection closed, the file then holds no byte of a purged node's
;;;      words (R3); beside a server, it may until the server stops.
;;; The database's refusals (&db-refused, &db-unavailable) are a line and
;;; status 1; any other raise goes on. It takes no option (Q3). Its SQL is
;;; the store's: nothing here names a statement.
(library (techo search-rebuild)
  (export search-rebuild! search-rebuild-command!)
  (import (rnrs)
          (only (techo migrations) latest-version)
          (only (techo db) check-db)
          (only (techo transaction) write-start write-step)
          (only (techo doorway) doorway-set-up doorway-tear-down run-job! make-job-shell
                db-refused? db-refused-line db-unavailable? db-unavailable-reason
                db-unavailable-expected db-unavailable-found)
          (only (techo node-store) rebuild-index!))

  ;;; The lines

  ;; unavailable-line : &db-unavailable -> String
  ;; The busy and moved lines as the `user` commands print them.
  (define (unavailable-line e)
    (case (db-unavailable-reason e)
      ((busy) "the database is busy: another program holds it")
      ((moved)
       (string-append "the database changed under this command: it is at version "
                      (number->string (db-unavailable-found e))
                      " and this binary expects "
                      (number->string (db-unavailable-expected e))))
      (else "the database is unavailable")))

  ;; rebuilt-line : Natural -> String
  (define (rebuilt-line n)
    (string-append "the search index is rebuilt: " (number->string n)
                   (if (= n 1) " node" " nodes")))

  ;; done, refused : String -> (values Natural (Listof String) (Listof String))
  (define (done line) (values 0 (list line) '()))
  (define (refused line) (values 1 '() (list line)))

  ;;; The command

  ;; search-rebuild! : String (Listof Migration) -> (values Natural (Listof String) (Listof String))
  ;; The database at PATH, of MIGRATIONS: the exit status, the lines for
  ;; standard output and for standard error. 0 and the count of nodes
  ;; indexed, every account's (each node with a snapshot: none purged);
  ;; 1 and check-db's line for a file it refuses, or the line of the
  ;; doorway's refusal: the file not writable, busy past the busy timeout,
  ;; or migrated under the command once it was open.
  (define (search-rebuild! path migrations)
    (let ((verdict (check-db path migrations)))
      (if (pair? verdict)
          (refused (caddr verdict))
          (guard (e ((db-refused? e) (refused (db-refused-line e)))
                    ((db-unavailable? e) (refused (unavailable-line e))))
            (let ((b (doorway-set-up path 'read-write migrations)))
              (dynamic-wind
                (lambda () #f)
                (lambda ()
                  (let-values (((state command) (write-start (latest-version migrations))))
                    (done (rebuilt-line
                           (run-job! write-step state (make-job-shell b) rebuild-index!)))))
                (lambda () (doorway-tear-down b))))))))

  ;; search-rebuild-command! : String (Listof Migration) -> Natural
  ;; search-rebuild!, its lines printed: standard output's as they are,
  ;; standard error's after "techo: ", each one write. Answers the status.
  (define (search-rebuild-command! path migrations)
    (let-values (((status out err) (search-rebuild! path migrations)))
      (for-each (lambda (l) (say! (current-output-port) (string-append l "\n"))) out)
      (for-each (lambda (l) (say! (current-error-port) (string-append "techo: " l "\n"))) err)
      status))

  ;; say! : TextualOutputPort String -> Void      written and flushed at once
  (define (say! out text)
    (put-string out text)
    (flush-output-port out))
)
