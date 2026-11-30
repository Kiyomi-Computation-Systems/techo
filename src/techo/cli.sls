#!r6rs
;;; (techo cli): the program's arguments, parsed into a command. Pure.
;;;
;;; The parser is a table of (word . command) rows; a later slice's
;;; sub-command is one more row.
(library (techo cli)
  (export parse-command usage-text command-lock lock-verdict link-verdict database-directory)
  (import (rnrs))

  ;; commands : (Listof (Pairof String Symbol))
  (define commands
    '(("serve" . serve)
      ("migrate" . migrate)
      ("version" . version)
      ("health" . health)))

  ;; usage-text : String
  ;; The commands, one per line.
  (define usage-text
    (string-append
     "usage: techo COMMAND\n"
     "\n"
     "commands:\n"
     "  serve     run the server\n"
     "  migrate   create or update the database; stop the server first\n"
     "  version   print the version\n"
     "  health    ask the running server's /health; ok and exit 0 on a 200\n"
     "  user add --username NAME --email EMAIL   make an account\n"
     "  user password --email EMAIL   set an account's password, revoke its keys\n"
     "  search rebuild   build the search index again from the nodes\n"
     "  backup PATH [--scrub]   copy the database to PATH; the server may run\n"
     "  restore FILE   put the backup FILE in place; stop the server first\n"
     "\n"
     "user commands read the password from standard input, never the command line.\n"
     "backup --scrub leaves out the words of purged nodes, which the copy may hold.\n"))

  ;; user-commands : (Listof (List String Symbol (Listof String)))
  ;; The word, the command it makes and its options, in the order they are
  ;; handed to the command.
  (define user-commands
    '(("add" user-add ("--username" "--email"))
      ("password" user-password ("--email"))))

  ;; parse-user : (Listof String) -> (U Command-user (List 'usage String))
  ;; ARGS are the arguments after `user`.
  (define (parse-user args)
    (cond
      ((null? args) (list 'usage "no user command given"))
      ((assoc (car args) user-commands)
       => (lambda (row)
            (parse-options (car row) (cadr row) (caddr row) (cdr args) '())))
      (else (list 'usage (string-append "unknown user command: " (car args))))))

  ;; search-commands : (Listof (Pairof String Symbol))
  ;; The word after `search` and the command it makes. Each takes no
  ;; option and no argument (slice 7b's Q3).
  (define search-commands
    '(("rebuild" . search-rebuild)))

  ;; parse-search : (Listof String) -> (U Symbol (List 'usage String))
  ;; ARGS are the arguments after `search`.
  (define (parse-search args)
    (cond
      ((null? args) (list 'usage "no search command given"))
      ((assoc (car args) search-commands)
       => (lambda (row)
            (if (null? (cdr args))
                (cdr row)
                (list 'usage (string-append "unexpected argument after search " (car args) ": "
                                            (cadr args))))))
      (else (list 'usage (string-append "unknown search command: " (car args))))))

  ;; option? : String -> Boolean     a word that begins with -
  (define (option? word)
    (and (positive? (string-length word)) (char=? (string-ref word 0) #\-)))

  ;; parse-backup : (Listof String) -> (U (List 'backup String Boolean) (List 'usage String))
  ;; ARGS are the arguments after `backup`: one PATH and --scrub at most
  ;; once, in either order. A word that begins with - is an option.
  (define (parse-backup args)
    (let loop ((args args) (path #f) (scrub? #f))
      (cond ((null? args)
             (if path (list 'backup path scrub?) (list 'usage "backup needs a PATH")))
            ((string=? (car args) "--scrub")
             (if scrub?
                 (list 'usage "backup: --scrub given twice")
                 (loop (cdr args) path #t)))
            ((option? (car args))
             (list 'usage (string-append "unknown option for backup: " (car args))))
            ((string=? (car args) "") (list 'usage "backup: the PATH is empty"))
            (path (list 'usage (string-append "unexpected argument for backup: " (car args))))
            (else (loop (cdr args) (car args) scrub?)))))

  ;; parse-restore : (Listof String) -> (U (List 'restore String) (List 'usage String))
  ;; ARGS are the arguments after `restore`: one FILE, no option.
  (define (parse-restore args)
    (cond ((null? args) (list 'usage "restore needs a FILE"))
          ((option? (car args))
           (list 'usage (string-append "unknown option for restore: " (car args))))
          ((string=? (car args) "") (list 'usage "restore: the FILE is empty"))
          ((pair? (cdr args))
           (list 'usage (string-append "unexpected argument for restore: " (cadr args))))
          (else (list 'restore (car args)))))

  ;; parse-options : String Symbol (Listof String) (Listof String)
  ;;                 (Listof (Pairof String String)) -> (U Command (List 'usage String))
  ;; Reads `--option value` pairs from ARGS into FOUND, then hands the values
  ;; to the command in the order of WANTED.
  (define (parse-options word command wanted args found)
    (define (usage . parts) (list 'usage (apply string-append parts)))
    (cond
      ((null? args)
       (let ((missing (filter (lambda (o) (not (assoc o found))) wanted)))
         (if (pair? missing)
             (usage "user " word " needs " (car missing))
             (cons command (map (lambda (o) (cdr (assoc o found))) wanted)))))
      ((not (member (car args) wanted))
       (if (and (positive? (string-length (car args)))
                (char=? (string-ref (car args) 0) #\-))
           (usage "unknown option for user " word ": " (car args))
           (usage "unexpected argument for user " word ": " (car args))))
      ((null? (cdr args))
       (usage "user " word ": " (car args) " needs a value"))
      ((assoc (car args) found)
       (usage "user " word ": " (car args) " given twice"))
      (else
       (parse-options word command wanted (cddr args)
                      (cons (cons (car args) (cadr args)) found)))))

  ;;; The run lock (slice 9a's fix round, V2)
  ;;
  ;; A directory's lock, flock(2) on the database's directory: `techo
  ;; restore` takes it exclusive for its whole run, inside its table;
  ;; every other command that opens the database takes it shared, before
  ;; it opens the file, for its whole run (serve: its whole life). Shared
  ;; holders never wait on each other. techo.sps takes it, in one place;
  ;; these say which and what an answer means.

  ;; command-lock : Command -> (U 'shared 'none)
  ;; The lock COMMAND takes in techo.sps: shared for serve, migrate,
  ;; search rebuild, user add, user password and backup; none for restore
  ;; (its table takes its own), version, health (a client of the server's
  ;; /health: it opens no database) and a usage (help).
  (define (command-lock command)
    (cond ((memq command '(serve migrate search-rebuild)) 'shared)
          ((and (pair? command) (memq (car command) '(user-add user-password backup))) 'shared)
          (else 'none)))

  ;; lock-verdict : Command (U 'held 'busy 'unsupported (List 'failed String)) String
  ;;                -> (U 'go (List 'refuse String) (List 'note String))
  ;; What COMMAND does with its shared lock's answer on directory DIR. busy
  ;; is a restore at work: refused, with the line (exit 1). held goes on.
  ;; failed (the directory cannot be opened) goes on: the command fails in
  ;; its own words where it failed before there was a lock, and migrate
  ;; still makes a file where it can. unsupported (the file system cannot
  ;; lock) goes on; serve says so in one log line, as a restore cannot see
  ;; it by the lock then, only by the database's own.
  (define (lock-verdict command answer dir)
    (cond ((eq? answer 'busy)
           (list 'refuse "a techo restore is running on this database: wait for it to finish"))
          ((and (eq? answer 'unsupported) (eq? command 'serve))
           (list 'note (string-append "the directory " dir " cannot be locked: a techo restore cannot"
                                      " see this server by the lock, only by the database's own lock")))
          (else 'go)))

  ;; link-verdict : Command (U 'none 'link 'dangling) String -> (U 'go (List 'refuse String))
  ;; What COMMAND does with what TECHO_DB_PATH, PATH, is: no link, a link
  ;; to a file, or a link to nothing (one that cannot be followed too). A
  ;; command that takes the lock shared refuses a link to nothing, exit 1,
  ;; before it opens anything: SQLite would make the database at the
  ;; link's target, in a directory the lock never saw (F3). Every other
  ;; answer goes on; restore refuses a link to nothing at its look.
  (define (link-verdict command kind path)
    (if (and (eq? kind 'dangling) (eq? (command-lock command) 'shared))
        (list 'refuse (string-append "TECHO_DB_PATH is a link to nothing: " path))
        'go))

  ;; database-directory : String -> String
  ;; The directory of the absolute PATH, which the lock is taken on: the
  ;; real path of the database, its link's target when TECHO_DB_PATH is a
  ;; link (the caller resolves it, as restore does).
  (define (database-directory path)
    (let loop ((i (- (string-length path) 1)))
      (cond ((< i 0) ".")
            ((char=? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i)))
            (else (loop (- i 1))))))

  ;; parse-command : (Listof String) -> Command
  ;; ARGS are the arguments after the program's name.
  ;; Command is (U 'serve 'migrate 'version 'health 'search-rebuild
  ;;                (List 'user-add String String) (List 'user-password String)
  ;;                (List 'backup String Boolean) (List 'restore String)
  ;;                (List 'usage String))
  ;; The words after `user` are options in any order, each needed once; their
  ;; values are passed through unjudged. There is no password option. The
  ;; word after `search` takes nothing after it. `backup` takes a PATH and
  ;; --scrub, `restore` a FILE: each passed through unjudged but for being
  ;; empty. `serve`, `migrate`, `version` and `health` take nothing after.
  (define (parse-command args)
    (cond
      ((null? args) (list 'usage "no command given"))
      ((string=? (car args) "user") (parse-user (cdr args)))
      ((string=? (car args) "search") (parse-search (cdr args)))
      ((string=? (car args) "backup") (parse-backup (cdr args)))
      ((string=? (car args) "restore") (parse-restore (cdr args)))
      ((member (car args) '("--help" "help")) (list 'usage ""))
      ((assoc (car args) commands)
       => (lambda (row)
            (if (null? (cdr args))
                (cdr row)
                (list 'usage
                      (string-append "unexpected argument after "
                                     (car args) ": " (cadr args))))))
      (else (list 'usage (string-append "unknown command: " (car args))))))
)
