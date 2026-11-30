#!r6rs
;;; The cli suite: (techo cli) turns the arguments after the program's name
;;; into a command, or into a usage line saying what was wrong; and says
;;; which run lock each command takes and what it does with the lock's
;;; answer (slice 9a's fix round, V2), which techo.sps is held to here by
;;; real processes in a directory a child holds locked.
;;;
;;; Everything that can raise is computed under a guard, and a raise comes
;;; out as a sentinel the expected value never is.
(import (rnrs)
        (only (chezscheme) mkdir directory-list file-directory? current-directory current-time
                           time-second system getenv library-directories sleep make-time)
        (srfi :64)
        (techo-testing)
        (techo cli))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; parse : (Listof String) -> (U Command (List 'raised String))
(define (parse args) (attempt (lambda () (parse-command args))))

;; usage-message : (Listof String) -> (U String 'not-usage (List 'raised String))
(define (usage-message args)
  (let ((c (parse args)))
    (if (and (pair? c) (eq? (car c) 'usage) (pair? (cdr c)) (string? (cadr c)))
        (cadr c)
        'not-usage)))

;; contains? : String String -> Boolean
(define (contains? s sub)
  (let ((n (string-length s)) (m (string-length sub)))
    (let loop ((i 0))
      (cond ((> (+ i m) n) #f)
            ((string=? (substring s i (+ i m)) sub) #t)
            (else (loop (+ i 1)))))))

;; lines : String -> (Listof String)
(define (lines s)
  (let loop ((cs (string->list s)) (cur '()) (acc '()))
    (cond ((null? cs) (reverse (if (null? cur) acc (cons (list->string (reverse cur)) acc))))
          ((char=? (car cs) #\newline) (loop (cdr cs) '() (cons (list->string (reverse cur)) acc)))
          (else (loop (cdr cs) (cons (car cs) cur) acc)))))

(test-begin "cli")

(test-equal "serve parses to serve" 'serve (parse '("serve")))
(test-equal "version parses to version" 'version (parse '("version")))
(test-equal "migrate parses to migrate" 'migrate (parse '("migrate")))

(test-equal "extra arguments after migrate: usage naming the extra word"
  #t
  (let ((m (usage-message '("migrate" "x"))))
    (and (string? m) (contains? m "x"))))

(test-equal "migrate x: a usage form"
  'usage
  (let ((c (parse '("migrate" "x")))) (and (pair? c) (car c))))

(test-equal "no arguments: usage with a message"
  #t
  (let ((m (usage-message '()))) (and (string? m) (> (string-length m) 0))))

(test-equal "no arguments: is a usage form"
  'usage
  (let ((c (parse '()))) (and (pair? c) (car c))))

(test-equal "unknown command: usage naming the word"
  #t
  (let ((m (usage-message '("frobnicate"))))
    (and (string? m) (contains? m "frobnicate"))))

(test-equal "unknown command: the message is one line"
  '(#t)
  (let ((m (usage-message '("frobnicate"))))
    (list (and (string? m) (= (length (lines m)) 1)))))

(test-equal "extra arguments after serve: usage naming the extra word"
  #t
  (let ((m (usage-message '("serve" "--port"))))
    (and (string? m) (contains? m "--port"))))

(test-equal "extra arguments after version: usage naming the extra word"
  #t
  (let ((m (usage-message '("version" "now"))))
    (and (string? m) (contains? m "now"))))

(test-equal "--help: usage with an empty message"
  '(usage "")
  (parse '("--help")))

(test-equal "help: usage with an empty message"
  '(usage "")
  (parse '("help")))

(test-equal "a command is matched exactly, not by prefix"
  #t
  (let ((m (usage-message '("serv")))) (and (string? m) (contains? m "serv"))))

(test-equal "a command is case-sensitive"
  #t
  (let ((m (usage-message '("SERVE")))) (string? m)))

(test-equal "usage-text is a string"
  #t
  (attempt (lambda () (string? usage-text))))

;; starts-with? : String String -> Boolean
(define (starts-with? s prefix)
  (and (>= (string-length s) (string-length prefix))
       (string=? (substring s 0 (string-length prefix)) prefix)))

;; line-for : String -> (U String #f)
;; The usage line that BEGINS with "  WORD " (the command's own line), not one
;; that merely mentions the word.
(define (line-for word)
  (let ((hits (filter (lambda (l) (starts-with? l (string-append "  " word " ")))
                      (lines usage-text))))
    (and (= (length hits) 1) (car hits))))

(test-equal "usage-text has one line that begins with the serve command"
  #t
  (attempt (lambda () (and (line-for "serve") #t))))

(test-equal "usage-text has one line that begins with the version command"
  #t
  (attempt (lambda () (and (line-for "version") #t))))

(test-equal "usage-text has one line that begins with the migrate command"
  #t
  (attempt (lambda () (and (line-for "migrate") #t))))

(test-equal "usage-text: serve and version are different lines"
  #t
  (attempt (lambda () (not (equal? (line-for "serve") (line-for "version"))))))

(test-equal "usage-text: the serve line does not mention the other commands"
  #f
  (attempt (lambda ()
             (let ((l (line-for "serve")))
               (or (not l) (contains? l "migrate") (contains? l "version"))))))

(test-equal "usage-text: the migrate line tells you to stop the server first (D6)"
  #t
  (attempt (lambda ()
             (let ((l (line-for "migrate")))
               (and l (contains? l "stop the server first"))))))

(test-equal "usage-text: the migrate line is one short line"
  #t
  (attempt (lambda ()
             (let ((l (line-for "migrate")))
               (and l (< (string-length l) 80))))))

;;; techo user

(test-equal "user add: the options in one order"
  '(user-add "ann" "a@example.com")
  (parse '("user" "add" "--username" "ann" "--email" "a@example.com")))
(test-equal "user add: the options in the other order"
  '(user-add "ann" "a@example.com")
  (parse '("user" "add" "--email" "a@example.com" "--username" "ann")))
(test-equal "user password: parses"
  '(user-password "a@example.com")
  (parse '("user" "password" "--email" "a@example.com")))

(test-equal "user add: any string is passed through, even an odd one"
  '(user-add "" "not an email")
  (parse '("user" "add" "--username" "" "--email" "not an email")))
(test-equal "user add: a value that starts with - follows its option"
  '(user-add "-x" "--username")
  (parse '("user" "add" "--username" "-x" "--email" "--username")))
(test-equal "user password: a value that starts with - follows its option"
  '(user-password "--email")
  (parse '("user" "password" "--email" "--email")))

(test-equal "user add: no username"
  '(usage "user add needs --username")
  (parse '("user" "add" "--email" "a@b")))
(test-equal "user add: no email"
  '(usage "user add needs --email")
  (parse '("user" "add" "--username" "ann")))
(test-equal "user add: no options at all names the first one missing"
  '(usage "user add needs --username")
  (parse '("user" "add")))
(test-equal "user password: no email"
  '(usage "user password needs --email")
  (parse '("user" "password")))
(test-equal "user add: a repeated option"
  '(usage "user add: --username given twice")
  (parse '("user" "add" "--username" "a" "--email" "b" "--username" "c")))
(test-equal "user password: a repeated option"
  '(usage "user password: --email given twice")
  (parse '("user" "password" "--email" "a" "--email" "a")))
(test-equal "user add: an unknown option"
  '(usage "unknown option for user add: --foo")
  (parse '("user" "add" "--username" "a" "--email" "b" "--foo" "c")))
(test-equal "user password: --username is unknown there"
  '(usage "unknown option for user password: --username")
  (parse '("user" "password" "--username" "a" "--email" "b")))
(test-equal "user add: --password is an unknown option"
  '(usage "unknown option for user add: --password")
  (parse '("user" "add" "--username" "a" "--email" "b" "--password" "hunter2")))
(test-equal "user password: --password is an unknown option"
  '(usage "unknown option for user password: --password")
  (parse '("user" "password" "--password" "hunter2" "--email" "b")))
(test-equal "user add: an option with no value at the end"
  '(usage "user add: --email needs a value")
  (parse '("user" "add" "--username" "a" "--email")))
(test-equal "user password: an option with no value"
  '(usage "user password: --email needs a value")
  (parse '("user" "password" "--email")))
(test-equal "user add: a stray argument"
  '(usage "unexpected argument for user add: stray")
  (parse '("user" "add" "stray" "--username" "a" "--email" "b")))
(test-equal "user add: a stray argument at the end"
  '(usage "unexpected argument for user add: stray")
  (parse '("user" "add" "--username" "a" "--email" "b" "stray")))
(test-equal "user: alone"
  '(usage "no user command given")
  (parse '("user")))
(test-equal "user: an unknown word"
  '(usage "unknown user command: foo")
  (parse '("user" "foo")))
(test-equal "user: a command is case-sensitive"
  '(usage "unknown user command: Add")
  (parse '("user" "Add" "--username" "a" "--email" "b")))

(test-equal "usage-text: the user add line names its options and is short"
  #t
  (attempt (lambda ()
             (let ((l (line-for "user add")))
               (and l (contains? l "--username") (contains? l "--email")
                    (< (string-length l) 80))))))
(test-equal "usage-text: the user password line names its option and is short"
  #t
  (attempt (lambda ()
             (let ((l (line-for "user password")))
               (and l (contains? l "--email") (not (contains? l "--password"))
                    (< (string-length l) 80))))))
(test-equal "usage-text: says the password is read from standard input"
  #t
  (attempt (lambda () (contains? usage-text "standard input"))))

;;; techo search rebuild (slice 7b)

(test-equal "search rebuild parses to search-rebuild"
  'search-rebuild
  (parse '("search" "rebuild")))
(test-equal "search: alone"
  '(usage "no search command given")
  (parse '("search")))
(test-equal "search: an unknown word, and a word in another case"
  '((usage "unknown search command: index") (usage "unknown search command: Rebuild"))
  (list (parse '("search" "index")) (parse '("search" "Rebuild"))))
(test-equal "search rebuild takes no option and no argument (Q3)"
  '((usage "unexpected argument after search rebuild: --force")
    (usage "unexpected argument after search rebuild: now"))
  (list (parse '("search" "rebuild" "--force")) (parse '("search" "rebuild" "now"))))

(test-equal "usage-text: the search rebuild line is one short line, and lists the command once"
  #t
  (attempt (lambda ()
             (let ((l (line-for "search rebuild")))
               (and l (contains? l "index") (< (string-length l) 80))))))

;;; techo backup and techo restore (slice 9a)

(test-equal "backup PATH parses, the PATH passed through; --scrub before or after it"
  '((backup "b.db" #f) (backup "/x/it's a b.db" #f) (backup "b.db" #t) (backup "b.db" #t))
  (list (parse '("backup" "b.db")) (parse '("backup" "/x/it's a b.db"))
        (parse '("backup" "--scrub" "b.db")) (parse '("backup" "b.db" "--scrub"))))
(test-equal "backup: no PATH; --scrub alone"
  '((usage "backup needs a PATH") (usage "backup needs a PATH"))
  (list (parse '("backup")) (parse '("backup" "--scrub"))))
(test-equal "backup: an unknown option, before and after the PATH; a flag in another case"
  '((usage "unknown option for backup: --force") (usage "unknown option for backup: -s")
    (usage "unknown option for backup: --SCRUB"))
  (list (parse '("backup" "--force" "b.db")) (parse '("backup" "b.db" "-s")) (parse '("backup" "--SCRUB" "b.db"))))
(test-equal "backup: two PATHs; --scrub twice; an empty PATH"
  '((usage "unexpected argument for backup: c.db") (usage "backup: --scrub given twice")
    (usage "backup: the PATH is empty"))
  (list (parse '("backup" "b.db" "c.db")) (parse '("backup" "--scrub" "b.db" "--scrub"))
        (parse '("backup" ""))))
(test-equal "restore FILE parses, the FILE passed through"
  '((restore "b.db") (restore "/x/it's a b.db"))
  (list (parse '("restore" "b.db")) (parse '("restore" "/x/it's a b.db"))))
(test-equal "restore: no FILE; two; an option; an empty FILE"
  '((usage "restore needs a FILE") (usage "unexpected argument for restore: c.db")
    (usage "unknown option for restore: --force") (usage "restore: the FILE is empty"))
  (list (parse '("restore")) (parse '("restore" "b.db" "c.db")) (parse '("restore" "--force"))
        (parse '("restore" ""))))

(test-equal "usage-text: the backup line names PATH and --scrub, and is one short line"
  #t
  (attempt (lambda ()
             (let ((l (line-for "backup")))
               (and l (contains? l "PATH") (contains? l "--scrub") (< (string-length l) 80))))))
(test-equal "usage-text: the restore line names FILE, tells you to stop the server first, and is one short line"
  #t
  (attempt (lambda ()
             (let ((l (line-for "restore")))
               (and l (contains? l "FILE") (contains? l "stop the server first") (< (string-length l) 80))))))
(test-equal "usage-text: says what --scrub leaves out"
  #t
  (attempt (lambda () (contains? usage-text "--scrub leaves out"))))

;;; techo health (slice 9b)

(test-equal "health parses to health"
  'health
  (parse '("health")))
(test-equal "health takes no argument and no option"
  '((usage "unexpected argument after health: extra") (usage "unexpected argument after health: --port"))
  (list (parse '("health" "extra")) (parse '("health" "--port"))))
(test-equal "usage-text: the health line says it asks the running server's /health, and is one short line"
  #t
  (attempt (lambda ()
             (let ((l (line-for "health")))
               (and l (contains? l "running server's /health") (< (string-length l) 80))))))

;;; The run lock (slice 9a's fix round, V2)

(test-equal "command-lock: every command that opens the database takes the lock shared; restore none here (its table takes it exclusive); version, health, help and a usage none"
  '(shared shared shared shared shared shared none none none none none)
  (attempt (lambda ()
             (map command-lock
                  (list 'serve 'migrate 'search-rebuild '(user-add "a" "b") '(user-password "b")
                        '(backup "b.db" #f) '(restore "f.db") 'version (parse-command '("health"))
                        '(usage "") '(usage "unknown command: x"))))))

(define restore-line "a techo restore is running on this database: wait for it to finish")
(define unsupported-line
  "the directory /v cannot be locked: a techo restore cannot see this server by the lock, only by the database's own lock")

(test-equal "lock-verdict: held and failed go on (a failure is the command's to meet in its own words); busy is a restore at work, refused with its line; unsupported goes on, serve with one log line"
  (list 'go 'go (list 'refuse restore-line) (list 'refuse restore-line) 'go (list 'note unsupported-line)
        'go)
  (attempt (lambda ()
             (list (lock-verdict 'migrate 'held "/v")
                   (lock-verdict 'migrate '(failed "No such file or directory") "/v")
                   (lock-verdict 'migrate 'busy "/v")
                   (lock-verdict 'serve 'busy "/v")
                   (lock-verdict '(backup "b.db" #f) 'unsupported "/v")
                   (lock-verdict 'serve 'unsupported "/v")
                   (lock-verdict 'serve 'held "/v")))))

(define dangling-line "TECHO_DB_PATH is a link to nothing: /v/techo.db")

(test-equal "link-verdict (F3): every command that takes the lock shared refuses a link to nothing, with its line; a link to a file and no link go on; restore, version and help go on (restore refuses a link to nothing at its look)"
  (list (list 'refuse dangling-line) (list 'refuse dangling-line) (list 'refuse dangling-line)
        (list 'refuse dangling-line) (list 'refuse dangling-line) (list 'refuse dangling-line)
        'go 'go 'go 'go 'go 'go 'go)
  (attempt (lambda ()
             (append (map (lambda (c) (link-verdict c 'dangling "/v/techo.db"))
                          (list 'serve 'migrate 'search-rebuild '(user-add "a" "b") '(user-password "b")
                                '(backup "b.db" #f)))
                     (list (link-verdict '(restore "f.db") 'dangling "/v/techo.db")
                           (link-verdict 'version 'dangling "/v/techo.db")
                           (link-verdict '(usage "") 'dangling "/v/techo.db")
                           (link-verdict 'migrate 'link "/v/techo.db")
                           (link-verdict 'migrate 'none "/v/techo.db")
                           (link-verdict 'serve 'link "/v/techo.db")
                           (link-verdict '(backup "b.db" #t) 'none "/v/techo.db"))))))

(test-equal "database-directory: an absolute path's directory; the root's"
  '("/v" "/" "/a/b")
  (attempt (lambda () (map database-directory '("/v/techo.db" "/techo.db" "/a/b/c")))))

;;; techo.sps with the lock held by a child (tests/lock-child.sps)

(define (s+ . xs) (apply string-append xs))
(define (quote-word s)
  (s+ "'" (apply string-append (map (lambda (c) (if (char=? c #\') "'\\''" (string c))) (string->list s))) "'"))
(define (chez) (let ((c (getenv "CHEZ"))) (if (and c (> (string-length c) 0)) c "scheme")))
(define (libdirs)
  (let ((ds (map car (library-directories))))
    (fold-left (lambda (acc d) (s+ acc ":" d)) (car ds) (cdr ds))))
(define (file-text p)
  (guard (e (#t ""))
    (call-with-input-file p (lambda (i) (let ((s (get-string-all i))) (if (eof-object? s) "" s))))))

(define test-dir
  (let ((t (current-time)))
    (guard (e (#t #f))
      (unless (file-directory? "build") (mkdir "build" #o755))
      (system "rm -rf build/test-cli")
      (mkdir "build/test-cli" #o755)
      (let ((d (s+ "build/test-cli/" (number->string (time-second t)))))
        (mkdir d #o755)
        (s+ (current-directory) "/" d)))))

;; techo : String (Listof String) -> (List Status String String)
;; techo.sps ARGS with TECHO_DB_PATH=DB, standard input empty.
(define (techo db args)
  (let ((out (s+ test-dir "/run.out")) (err (s+ test-dir "/run.err")) (st (s+ test-dir "/run.status")))
    (system (s+ "env TECHO_DB_PATH=" (quote-word db) " CHEZ_HTTP_HOST=127.0.0.1 CHEZ_HTTP_PORT=0 "
                (quote-word (chez)) " --libdirs " (quote-word (libdirs)) " --program techo.sps"
                (fold-left (lambda (acc a) (s+ acc " " (quote-word a))) "" args)
                " </dev/null >" (quote-word out) " 2>" (quote-word err) "; echo $? > " (quote-word st)))
    (list (string->number (car (lines (file-text st)))) (file-text out) (file-text err))))

;; with-child-lock : String Symbol (-> A) -> A
;; DIR locked by a child holding it MODE while THUNK runs; the child killed after.
(define (with-child-lock dir mode thunk)
  (let ((out (s+ dir ".lock.out")) (pid (s+ dir ".lock.pid")))
    (system (s+ "( exec " (quote-word (chez)) " --libdirs " (quote-word (libdirs))
                " --program tests/lock-child.sps " (quote-word dir) " " (symbol->string mode)
                " ) > " (quote-word out) " 2>&1 & echo $! > " (quote-word pid)))
    (let wait ((n 0))
      (when (and (< n 1000) (not (string=? (file-text out) "locked\n")))
        (sleep (make-time 'time-duration 10000000 0))
        (wait (+ n 1))))
    (dynamic-wind
      (lambda () #f)
      thunk
      (lambda () (system (s+ "kill -9 $(cat " (quote-word pid) ") >/dev/null 2>&1; sleep 0.2"))))))

(define refused (list 1 "" (s+ "techo: " restore-line "\n")))

(test-equal "a directory a restore holds (exclusive, by a child): migrate, search rebuild, backup, user add, user password and serve are each refused before they open the database: 1 and the one line; the directory as it was"
  (list refused refused refused refused refused refused '())
  (attempt (lambda ()
             (let ((d (s+ test-dir "/held")) (db (s+ test-dir "/held/techo.db")))
               (mkdir d #o755)
               (with-child-lock d 'exclusive
                 (lambda ()
                   (list (techo db '("migrate"))
                         (techo db '("search" "rebuild"))
                         (techo db (list "backup" (s+ test-dir "/held-backup.db")))
                         (techo db '("user" "add" "--username" "ann" "--email" "a@example.com"))
                         (techo db '("user" "password" "--email" "a@example.com"))
                         (techo db '("serve"))
                         (directory-list d))))))))

(test-equal "version and help take no lock: they answer 0 in a directory a restore holds"
  '((0 #t) (0 #t) (0 #t))
  (attempt (lambda ()
             (let ((d (s+ test-dir "/held2")) (db (s+ test-dir "/held2/techo.db")))
               (mkdir d #o755)
               (with-child-lock d 'exclusive
                 (lambda ()
                   (map (lambda (args) (let ((r (techo db args))) (list (car r) (string=? (caddr r) ""))))
                        '(("version") ("help") ("--help")))))))))

(test-equal "a directory another command holds shared (a child): migrate is not refused, and makes the database"
  (list 0 #t)
  (attempt (lambda ()
             (let ((d (s+ test-dir "/shared")) (db (s+ test-dir "/shared/techo.db")))
               (mkdir d #o755)
               (with-child-lock d 'shared
                 (lambda ()
                   (let ((r (techo db '("migrate"))))
                     (list (car r) (and (member "techo.db" (directory-list d)) #t)))))))))

(test-equal "TECHO_DB_PATH a link to nothing (F3): serve, search rebuild, backup, user add, user password and migrate each refuse it before they open anything: 1 and the one line; no file made at the link's target"
  (let ((link (s+ test-dir "/dangling-a/link.db")))
    (let ((r (list 1 "" (s+ "techo: TECHO_DB_PATH is a link to nothing: " link "\n"))))
      (list r r r r r r '() '())))
  (attempt (lambda ()
             (let ((a (s+ test-dir "/dangling-a")) (b (s+ test-dir "/dangling-b")))
               (mkdir a #o755)
               (mkdir b #o755)
               (system (s+ "ln -s ../dangling-b/target.db " (quote-word (s+ a "/link.db"))))
               (let ((db (s+ a "/link.db")))
                 ;; serve first and migrate last: a build that lets them
                 ;; through then fails at once (nothing at the target yet)
                 ;; and never leaves a server running.
                 (list (techo db '("serve"))
                       (techo db '("search" "rebuild"))
                       (techo db (list "backup" (s+ test-dir "/dangling-backup.db")))
                       (techo db '("user" "add" "--username" "ann" "--email" "a@example.com"))
                       (techo db '("user" "password" "--email" "a@example.com"))
                       (techo db '("migrate"))
                       (directory-list b)
                       (filter (lambda (n) (not (string=? n "link.db"))) (directory-list a))))))))

(test-equal "a database's directory that is missing: migrate fails in its own words, as before the lock"
  (list 1 #f)
  (attempt (lambda ()
             (let ((r (techo (s+ test-dir "/no-such-dir/techo.db") '("migrate"))))
               (list (car r) (and (> (string-length (caddr r)) 0)
                                  (contains? (caddr r) "restore")))))))

(test-end "cli")

(exit (suite-exit-status runner))
