#!r6rs
;;; A test program, not a suite: another program that opens DB without
;;; reading it, as an idle sqlite3 shell does: sqlite3_open takes no lock,
;;; so restore's hold cannot keep it out (slice 9a's fix round, F1 and F2;
;;; tests/test-restore.sps). Once open it writes its process id to
;;; DIR/lazy.opened. Then for each SQL in turn it waits for DIR/lazy.go-I
;;; (I from 1), runs it with a busy timeout of 0, and writes
;;; DIR/lazy.result-I: ok, or SQLite's error code (busy, ...). Then it
;;; closes and exits 0. Each file is written whole, then renamed.
;;;
;;;   lazy-child.sps DB DIR SQL ...
(import (rnrs)
        (only (chezscheme) sleep make-time rename-file)
        (chez-sqlite3)
        (techo files))

(define (s+ . xs) (apply string-append xs))

;; note! : String String String -> Void     DIR/NAME holds TEXT, whole
(define (note! dir name text)
  (let ((tmp (s+ dir "/" name ".tmp")))
    (call-with-port (open-file-output-port tmp (file-options no-fail) (buffer-mode block) (native-transcoder))
      (lambda (p) (put-string p text)))
    (rename-file tmp (s+ dir "/" name))))

;; wait-for : String -> Void     until P is there, a minute at most
(define (wait-for p)
  (let loop ((n 0))
    (unless (or (file-exists? p) (> n 6000))
      (sleep (make-time 'time-duration 10000000 0))
      (loop (+ n 1)))))

(let* ((args (cdr (command-line)))
       (dir (cadr args))
       (db (open-database (car args) 'read-write '((busy-timeout . 0)))))
  (note! dir "lazy.opened" (number->string (process-id)))
  (let loop ((i 1) (sqls (cddr args)))
    (unless (null? sqls)
      (wait-for (s+ dir "/lazy.go-" (number->string i)))
      (note! dir (s+ "lazy.result-" (number->string i))
             (guard (e ((sqlite-error? e) (symbol->string (sqlite-error-code e)))
                       (#t "raised"))
               (execute! db (car sqls))
               "ok"))
      (loop (+ i 1) (cdr sqls))))
  (close-database! db)
  (exit 0))
