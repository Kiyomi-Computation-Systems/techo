#!r6rs
;;; (request-rig): the real server under slice 10's layers 2 and 3
;;; (tests/test-request-replay.sps and tests/test-request-sync.sps). The
;;; whole stack, make-app inside wrap-server, on a real SQLite file behind
;;; the test doorway, raw HTTP through circuit's test host; and the
;;; translation between (request-model)'s world and that server.
;;;
;;;   the rig       one file a suite; a run (a model trace, or a seed) gets
;;;                 an account of its own, with two keys: the client's and
;;;                 the peer's, another device of the same account. A suite
;;;                 may renew the file (rig-renew!): a backup and a restore
;;;                 copy all of it
;;;   the names     a model node (A, P, P1, P2, C, B) is a v7 id of the
;;;                 run's own, so no two runs share a node; a model request
;;;                 ID (x0, x1, ...) is a v4 UUID, the same in every
;;;                 account (rule 5: IDs are per account)
;;;   a request     (request-client)'s Request sent as the route it names:
;;;                 a PUT (create or replace), a move, a trash, a purge (the
;;;                 node's DELETE), a link's PUT or DELETE, with its
;;;                 Techo-Request-Id; its body's text is the marks of its
;;;                 content, written as a list
;;;   a peer act    (request-model)'s peer steps, sent by the peer's key at
;;;                 the revision the caller names
;;;   an answer     what the client read, as the reference client takes it
;;;                 (real->answer, real->lookup), or as a view of the fields
;;;                 layer 2 compares (answer-view, lookup-view)
;;;   the file      the run's change rows, nodes and links, read with SQL,
;;;                 in the model's names
;;;   the mark      (slice 11) a copy is sent with the Techo-Mark of the
;;;                 model's mark it carries (m0, m1, ...), none for none;
;;;                 each answer's Techo-Mark is named by the run's order of
;;;                 first appearance: the first text the run sees is m0, the
;;;                 next m1 (mark-name!). The run's first answer is a read
;;;                 of the file as the run starts (start-mark!), the mark the
;;;                 model's client starts synced to
;;;   a restore     (slice 11) the real thing, as far as one process can
;;;                 make it: rig-backup! is `techo backup`'s own library
;;;                 procedure, backup!, beside the running server, as
;;;                 techo.sps calls it; rig-restore! stops the server (the
;;;                 doorway's readers, then its writer: no connection left
;;;                 on the file), runs `techo restore`'s, restore!, as
;;;                 techo.sps's restore-command! calls it (the wall clock,
;;;                 chez-sodium's random bytes, this process's id, the
;;;                 directory synced), and starts the server again: a new
;;;                 doorway and the stack over it. The new mark is the one
;;;                 restore! writes; nothing here writes a mark.
;;;                 NOT exercised, by this: techo.sps itself (the command
;;;                 line, TECHO_DB_PATH, the exit status, the lines
;;;                 printed); the run lock that `techo serve` and `techo
;;;                 backup` take shared (locked-config!): the in-process
;;;                 server takes none, so restore's lock is free because
;;;                 nothing here takes it, while its probe and hold do meet
;;;                 a doorway left open; `techo serve`'s own stop and start
;;;                 (machine 3, its check of the file): the server here is
;;;                 the test doorway (one write thread, one read thread) and
;;;                 make-app; and two processes: the commands run in this
;;;                 one, so a restore's locks are this process's.
;;;                 tests/test-restore.sps runs the true commands once
;;;
;;; Test-only: it lives in tests/. Everything here raises as it is: a suite
;;; computes what it calls under a guard of its own.
(library (request-rig)
  (export open-rig close-rig! rig-read rig-write rig-backup! rig-restore! rig-restores rig-renew! rig-accounts
          new-account! acct-number acct-owner acct-client acct-peer
          node-syms node-text node-bytes node-sym rid-text rid-bytes rid-sym
          content-text text-content
          mark-name! mark-text start-mark! answer-mark-name
          rig-send send-request send-peer send-lookup send-head
          real->answer real->lookup real->head real->marked-answer real->marked-lookup
          answer-view model-answer-view lookup-view model-lookup-view
          real-changes real-state real-live real-newest)
  (import (rnrs)
          (only (chezscheme) current-directory current-time time-second time-nanosecond directory-list)
          (only (http-support) exchange answer-status answer-json answer-header fresh-dir in-host
                step-clock byte-sequence bearer)
          (only (jsonparse easy) json->string)
          (only (techo doorway) make-test-doorway db-read db-write doorway-stop-readers!
                doorway-stop-writer! tx-query)
          (only (techo migrations) migrations)
          (only (techo db) migrate!)
          (only (techo app) make-app wrap-server)
          (only (techo store) insert-account! insert-key!)
          (only (techo keys) key-secret)
          (only (techo auth) key-hash)
          (only (techo files) process-id sync-directory! remove-if-present!)
          (only (techo backup) backup!)
          (only (techo restore) restore!)
          (only (chez-sodium) random-bytes)
          (request-client))

  ;;; The rig

  ;; Rig: the file (an absolute path, as TECHO_DB_PATH is) and its
  ;; directory; its doorway and the stack over it (HANDLER), each made
  ;; again when the server starts again after a restore; the wall clock (a
  ;; vector of one: it only goes forward), the duration clock and the ids
  ;; the stack is made with, kept across a restart; the next account's
  ;; number; the latest backup's path (#f for none), how many backups and
  ;; restores the rig has made, and how many accounts the file now holds
  ;; (rig-accounts: since it was made, or renewed).
  (define-record-type rig
    (fields path dir (mutable doorway) (mutable handler) now clock ids (mutable next)
            (mutable backup) (mutable backups) (mutable restores) (mutable accounts)))

  ;; serve-on : Doorway (Vector Natural) (-> Natural) (Natural -> Bytevector) -> Handler
  ;; The whole stack over D: make-app's routes inside wrap-server, as the
  ;; program serves them.
  (define (serve-on d now clock ids)
    (wrap-server (make-app (lambda (job) (db-read d job)) (lambda (job) (db-write d job))
                           (lambda () (vector-ref now 0)) ids clock)
                 (lambda (line) #f) 10000 clock))

  ;; open-rig : String String -> Rig
  ;; build/DIR/<unique>/NAME, by its absolute path, migrated afresh, the
  ;; test doorway on it, and the whole stack over it.
  (define (open-rig dir name)
    (let* ((dir (string-append (current-directory) "/" (fresh-dir dir)))
           (p (string-append dir "/" name))
           (d (begin (migrate! p migrations) (make-test-doorway p migrations 100)))
           (now (vector 1795515226123))
           (clock (step-clock 0 1))
           (ids (byte-sequence)))
      (make-rig p dir d (serve-on d now clock ids) now clock ids 1 #f 0 0 0)))

  ;; close-rig! : Rig -> Void     readers stop before the writer (traps.md)
  (define (close-rig! g)
    (guard (e (#t #f)) (doorway-stop-readers! (rig-doorway g)))
    (guard (e (#t #f)) (doorway-stop-writer! (rig-doorway g))))

  ;;; A backup and a restore, by the commands' own procedures

  (define (s+ . xs) (apply string-append xs))

  ;; wall-ms : -> Natural     the time of day in milliseconds, as techo.sps's wall-clock
  (define (wall-ms)
    (let ((t (current-time 'time-utc)))
      (+ (* (time-second t) 1000) (div (time-nanosecond t) 1000000))))

  ;; remove-database! : String -> Void     P and its side files, each when there
  (define (remove-database! p)
    (for-each (lambda (suf) (remove-if-present! (s+ p suf))) '("" "-wal" "-shm" "-journal")))

  ;; rig-backup! : Rig -> String
  ;; `techo backup PATH` beside the running server: backup!, as techo.sps's
  ;; backup-command! calls it (no scrub, the migrations, chez-sodium's
  ;; random bytes, this process's id, the directory synced), to
  ;; backup-<k>.db in the rig's directory. The rig's earlier backup is
  ;; removed first: a run restores only the backup taken at its start. A
  ;; status but 0 raises, with the lines. Answers the backup's path.
  (define (rig-backup! g)
    (let* ((k (+ 1 (rig-backups g)))
           (path (s+ (rig-dir g) "/backup-" (number->string k) ".db")))
      (when (rig-backup g) (remove-database! (rig-backup g)))
      (rig-backups-set! g k)
      (rig-backup-set! g #f)
      (let-values (((status out err) (backup! (rig-path g) path #f migrations random-bytes (process-id)
                                              sync-directory!)))
        (unless (= status 0) (assertion-violation 'rig-backup! "techo backup failed" status out err))
        (rig-backup-set! g path)
        path)))

  ;; rig-restore! : Rig String -> Void
  ;; `techo restore BACKUP` with the server stopped, as the command
  ;; requires, then the server started again: the doorway's readers, then
  ;; its writer, stopped; restore! as techo.sps's restore-command! calls it
  ;; (the backup, the live file, the migrations, the wall clock,
  ;; chez-sodium's random bytes, this process's id, the directory synced);
  ;; then a new test doorway on the file and the stack over it, the clocks
  ;; and the ids where they were. The file restore! set aside
  ;; (<live>.before-restore-<stamp>) is removed, as an operator may once
  ;; content. A status but 0 raises, with the lines, and the server is
  ;; started again all the same.
  (define (rig-restore! g backup)
    (close-rig! g)
    (let-values (((status out err)
                  (guard (e (#t (values 'raised '() (list e))))
                    (restore! backup (rig-path g) migrations wall-ms random-bytes sync-directory!))))
      (let ((d (make-test-doorway (rig-path g) migrations 100)))
        (rig-doorway-set! g d)
        (rig-handler-set! g (serve-on d (rig-now g) (rig-clock g) (rig-ids g))))
      (unless (eqv? status 0) (assertion-violation 'rig-restore! "techo restore failed" status out err))
      (rig-restores-set! g (+ 1 (rig-restores g)))
      (let ((aside (s+ (base-name (rig-path g)) ".before-restore-")))
        (for-each (lambda (n)
                    (when (and (>= (string-length n) (string-length aside))
                               (string=? (substring n 0 (string-length aside)) aside))
                      (remove-if-present! (s+ (rig-dir g) "/" n))))
                  (directory-list (rig-dir g))))))

  ;; rig-renew! : Rig -> Void
  ;; A fresh file in place of the rig's: the server stopped, the file, its
  ;; side files and the rig's backup removed, the file migrated afresh at
  ;; the same path, and the server started on it, the clocks and the ids
  ;; where they were, the next account's number going on. For the runs
  ;; with a restore: a backup and a restore copy the whole file, so on a
  ;; file that thousands of runs filled each costs ten times as much.
  (define (rig-renew! g)
    (close-rig! g)
    (remove-database! (rig-path g))
    (when (rig-backup g) (remove-database! (rig-backup g)) (rig-backup-set! g #f))
    (migrate! (rig-path g) migrations)
    (let ((d (make-test-doorway (rig-path g) migrations 100)))
      (rig-doorway-set! g d)
      (rig-handler-set! g (serve-on d (rig-now g) (rig-clock g) (rig-ids g))))
    (rig-accounts-set! g 0))

  ;; base-name : String -> String     what follows P's last slash
  (define (base-name p)
    (let loop ((i (- (string-length p) 1)))
      (cond ((< i 0) p)
            ((char=? (string-ref p i) #\/) (substring p (+ i 1) (string-length p)))
            (else (loop (- i 1))))))

  ;; rig-read, rig-write : Rig (Tx -> A) -> A     one job straight to the file
  (define (rig-read g job) (in-host (lambda () (db-read (rig-doorway g) job))))
  (define (rig-write g job) (in-host (lambda () (db-write (rig-doorway g) job))))

  ;;; Accounts

  ;; Acct: the run's number, its account's 16 bytes, the Authorization
  ;; headers of its two keys, and the marks the run has seen, each
  ;; Techo-Mark text with its name, in order of first appearance.
  ;; acct-number : Acct -> Natural
  ;; acct-owner : Acct -> Bytevector
  ;; acct-client, acct-peer : Acct -> Header     the client's key's, the peer's
  (define-record-type acct (fields number owner client peer (mutable marks)))

  ;; bytes-of : Natural Natural Natural -> Bytevector
  ;; LEN bytes: TAG, then K big-endian in the last four.
  (define (bytes-of len tag k)
    (let ((bv (make-bytevector len tag)))
      (let loop ((i 0))
        (when (< i 4)
          (bytevector-u8-set! bv (- len 1 i) (bitwise-and 255 (bitwise-arithmetic-shift-right k (* 8 i))))
          (loop (+ i 1))))
      bv))

  ;; new-account! : Rig -> Acct
  ;; The next run's account, with the client's key and the peer's: each
  ;; key's secret its own, as a key is found by its secret's hash.
  (define (new-account! g)
    (let* ((k (rig-next g))
           (owner (bytes-of 16 #xA0 k))
           (client-secret (key-secret (bytes-of 32 #xC1 k)))
           (peer-secret (key-secret (bytes-of 32 #xC2 k))))
      (rig-next-set! g (+ k 1))
      (rig-accounts-set! g (+ 1 (rig-accounts g)))
      (rig-write g (lambda (tx)
                     (let ((name (string-append "run" (number->string k))))
                       (insert-account! tx owner name (string-append name "@example.com") "argon2id-hash" 1000)
                       (insert-key! tx (bytes-of 16 #xC1 k) owner "client" (key-hash client-secret) 1100)
                       (insert-key! tx (bytes-of 16 #xC2 k) owner "peer" (key-hash peer-secret) 1200))))
      (make-acct k owner (bearer client-secret) (bearer peer-secret) '())))

  ;;; The marks a run sees (slice 11)

  ;; mark-names : (Listof Symbol)     the model's names, in the order a file takes them
  (define mark-names '(m0 m1 m2 m3 m4 m5 m6 m7))

  ;; mark-name! : Acct (U String #f) -> (U Symbol #f)
  ;; The run's name of the Techo-Mark text HEX: the name it was given when
  ;; the run first saw it, else the next of m0, m1, ...: names by order of
  ;; first appearance, as the model's file takes a mark it never had at
  ;; each restore. #f for no Techo-Mark.
  (define (mark-name! a hex)
    (and hex
         (cond ((assoc hex (acct-marks a)) => cdr)
               (else (let ((name (list-ref mark-names (length (acct-marks a)))))
                       (acct-marks-set! a (append (acct-marks a) (list (cons hex name))))
                       name)))))

  ;; mark-text : Acct Symbol -> String
  ;; The Techo-Mark text the run has seen under NAME; an assertion
  ;; violation for a name it has not seen: the client sends only a mark an
  ;; answer showed it.
  (define (mark-text a name)
    (let ((p (find (lambda (p) (eq? (cdr p) name)) (acct-marks a))))
      (unless p (assertion-violation 'mark-text "a mark the run has not seen" name (acct-marks a)))
      (car p)))

  ;; answer-mark-name : Acct Answer -> (U Symbol #f)     the name of ANS's Techo-Mark, #f for none
  (define (answer-mark-name a ans) (mark-name! a (answer-header ans "techo-mark")))

  ;; start-mark! : Rig Acct -> (U Symbol #f)
  ;; The run's first read of the file, as it starts: GET /v1/changes/latest
  ;; by the client's key. Its Techo-Mark is the file's as the model's
  ;; client starts, synced to it: m0 when no answer has named one before.
  (define (start-mark! g a)
    (answer-mark-name a (rig-send g (acct-client a) 'GET "/v1/changes/latest" '() #f)))

  ;;; Names

  ;; node-syms : (Listof Symbol)     the model's nodes, by their index
  (define node-syms '(A P P1 P2 C B))

  (define (node-index sym)
    (let loop ((xs node-syms) (i 1))
      (cond ((null? xs) (assertion-violation 'node-index "no such node" sym))
            ((eq? (car xs) sym) i)
            (else (loop (cdr xs) (+ i 1))))))

  (define hex-digits "0123456789abcdef")

  ;; hex12 : Natural -> String     N as twelve lower-case hex digits
  (define (hex12 n)
    (let loop ((n n) (i 0) (acc '()))
      (if (= i 12) (list->string acc) (loop (div n 16) (+ i 1) (cons (string-ref hex-digits (mod n 16)) acc)))))

  ;; hex-of : Bytevector -> String
  (define (hex-of bv)
    (apply string-append
           (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
                (bytevector->u8-list bv))))

  ;; uuid-bytes : String -> Bytevector     8-4-4-4-12 text to its 16 bytes
  (define (uuid-bytes text)
    (let ((h (list->string (filter (lambda (c) (not (char=? c #\-))) (string->list text)))))
      (u8-list->bytevector
       (let loop ((i 0) (acc '()))
         (if (= i 32) (reverse acc) (loop (+ i 2) (cons (string->number (substring h i (+ i 2)) 16) acc)))))))

  ;; tail-number : Bytevector -> Natural     the last six bytes, big-endian
  (define (tail-number bv)
    (let loop ((i 10) (n 0)) (if (= i 16) n (loop (+ i 1) (+ (* n 256) (bytevector-u8-ref bv i))))))

  ;; node-text : Acct Symbol -> String
  ;; The run's id of model node SYM: a v7 UUID, lower case, whose last
  ;; twelve hex digits are the run's number times 16 and the node's index.
  (define (node-text a sym)
    (string-append "0190b3a4-5c6d-7e8f-9a0b-" (hex12 (+ (* 16 (acct-number a)) (node-index sym)))))

  ;; node-bytes : Acct Symbol -> Bytevector
  (define (node-bytes a sym) (uuid-bytes (node-text a sym)))

  ;; node-sym : Acct Bytevector -> Symbol
  ;; The model's name of a node of the run; an assertion violation for any
  ;; other.
  (define (node-sym a bv)
    (let ((n (tail-number bv)))
      (unless (and (bytevector=? bv (uuid-bytes (string-append "0190b3a4-5c6d-7e8f-9a0b-" (hex12 n))))
                   (= (div n 16) (acct-number a)) (<= 1 (mod n 16) (length node-syms)))
        (assertion-violation 'node-sym "not a node of the run" (hex-of bv)))
      (list-ref node-syms (- (mod n 16) 1))))

  ;; id-number : Symbol -> Natural     x7's 7
  (define (id-number x)
    (let ((s (symbol->string x)))
      (or (and (> (string-length s) 1) (char=? (string-ref s 0) #\x) (string->number (substring s 1 (string-length s))))
          (assertion-violation 'id-number "not a request's ID" x))))

  ;; rid-text : Symbol -> String     model ID x<n> as a v4 UUID, lower case
  (define (rid-text x) (string-append "5f0c1d2e-3a4b-4c5d-8e6f-" (hex12 (id-number x))))

  ;; rid-bytes : Symbol -> Bytevector
  (define (rid-bytes x) (uuid-bytes (rid-text x)))

  ;; rid-sym : Bytevector -> Symbol     the model's ID of a request ID made here
  (define (rid-sym bv)
    (let ((x (string->symbol (string-append "x" (number->string (tail-number bv))))))
      (unless (bytevector=? bv (rid-bytes x))
        (assertion-violation 'rid-sym "not a request ID of the rig" (hex-of bv)))
      x))

  ;;; Content: the marks of a node's lineage, as a body's text

  ;; content-text : (Listof Symbol) -> String     '(a0 x1) as "(a0 x1)"
  (define (content-text marks)
    (call-with-string-output-port (lambda (p) (write marks p))))

  ;; text-content : String -> (Listof Symbol)     content-text's inverse
  (define (text-content s)
    (let ((x (read (open-string-input-port s))))
      (unless (and (list? x) (for-all symbol? x))
        (assertion-violation 'text-content "a body that is no list of marks" s))
      x))

  ;;; Sending

  ;; rig-send : Rig Header Symbol String (Listof Header) (U String #f) -> Answer
  ;; One request through the rig's handler, with AUTH, the wall clock
  ;; moved on a millisecond first.
  (define (rig-send g auth method target headers body)
    (let ((now (rig-now g)))
      (vector-set! now 0 (+ (vector-ref now 0) 1))
      (exchange (rig-handler g) method target
                (append (list auth) (if body (list (cons "Content-Type" "application/json")) '()) headers)
                body)))

  (define (node-path a sym) (string-append "/v1/nodes/" (node-text a sym)))
  (define (link-path a source type target)
    (string-append (node-path a source) "/links/" type "/" (node-text a target)))
  (define (match-h rev) (cons "If-Match" (string-append "\"" (number->string rev) "\"")))
  (define none-match (cons "If-None-Match" "*"))

  ;; doc : (U String #f) (Listof Symbol) (U Symbol #f) Acct -> String
  ;; A PUT's JSON: KIND (none for a replace), the title t, the body's text
  ;; the marks, text/plain, a create's PARENT (none for the top level).
  (define (doc kind marks parent a)
    (json->string (append (if kind (list (cons "kind" kind)) '())
                          (list (cons "title" "t") (cons "body" (content-text marks))
                                (cons "content_type" "text/plain"))
                          (if parent (list (cons "parent" (node-text a parent))) '()))))

  (define (move-doc parent a)
    (json->string (list (cons "parent" (if parent (node-text a parent) 'null)))))

  ;; send-request : Rig Acct Request (Symbol -> String) (U Header #f) [(U Symbol #f)] -> Answer
  ;; The client's request REQ, sent by the client's key as the route it
  ;; names, with ID-HEADER (its Techo-Request-Id, or #f for none) and
  ;; MARK, the model's mark its copy carries, as Techo-Mark (mark-text);
  ;; none for 'none or #f, or when not given. KIND-OF names a node's kind,
  ;; for a create. A put's body carries what it took the node to hold and
  ;; the intents it carries (a create's: the intents); a move's names its
  ;; parent; a trash and a purge send none.
  (define send-request
    (case-lambda
      ((g a req kind-of id-header) (send-request g a req kind-of id-header #f))
      ((g a req kind-of id-header mark)
       (send-request* g a req kind-of
                      (append (if id-header (list id-header) '())
                              (if (and mark (not (eq? mark 'none)))
                                  (list (cons "Techo-Mark" (mark-text a mark)))
                                  '()))))))

  (define (send-request* g a req kind-of extra)
    (let ((node (request-node req)) (pre (request-pre req)))
      (case (request-operation req)
        ((put)
         (if (eq? pre 'create)
             (rig-send g (acct-client a) 'PUT (node-path a node) (cons none-match extra)
                       (doc (kind-of node) (request-carries req) (request-parent req) a))
             (rig-send g (acct-client a) 'PUT (node-path a node) (cons (match-h pre) extra)
                       (doc #f (append (cadr (request-assumed req)) (request-carries req)) #f a))))
        ((move)
         (rig-send g (acct-client a) 'POST (string-append (node-path a node) "/move") (cons (match-h pre) extra)
                   (move-doc (request-parent req) a)))
        ((trash)
         (rig-send g (acct-client a) 'POST (string-append (node-path a node) "/trash") (cons (match-h pre) extra) #f))
        ((purge) (rig-send g (acct-client a) 'DELETE (node-path a node) (cons (match-h pre) extra) #f))
        ((link unlink)
         (let ((l (request-link req)))
           (rig-send g (acct-client a) (if (eq? (request-operation req) 'link) 'PUT 'DELETE)
                     (link-path a node (car l) (cadr l)) extra #f)))
        (else (assertion-violation 'send-request "the client sends put, move, trash, purge, link and unlink" req)))))

  ;; send-peer : Rig Acct (List Symbol ...) (U Natural #f) (Listof Symbol) (Symbol -> String) -> Answer
  ;; The peer's ACT, (request-model)'s, by the peer's key: a replace of the
  ;; node at REV whose body holds MARKS; a create (kind KIND-OF's, under the
  ;; act's parent) holding MARKS; a move at REV; a state change or a purge
  ;; at REV; a link made or removed. No ID.
  (define (send-peer g a act rev marks kind-of)
    (let ((what (car act)) (node (cadr act)) (auth (acct-peer a)))
      (case what
        ((write) (rig-send g auth 'PUT (node-path a node) (list (match-h rev)) (doc #f marks #f a)))
        ((create) (rig-send g auth 'PUT (node-path a node) (list none-match) (doc (kind-of node) marks (caddr act) a)))
        ((move) (rig-send g auth 'POST (string-append (node-path a node) "/move") (list (match-h rev))
                          (move-doc (caddr act) a)))
        ((trash untrash archive unarchive)
         (rig-send g auth 'POST (string-append (node-path a node) "/" (symbol->string what)) (list (match-h rev)) #f))
        ((purge) (rig-send g auth 'DELETE (node-path a node) (list (match-h rev)) #f))
        ((link unlink)
         (rig-send g auth (if (eq? what 'link) 'PUT 'DELETE) (link-path a node (caddr act) (cadddr act)) '() #f))
        (else (assertion-violation 'send-peer "no such act" act)))))

  ;; send-lookup : Rig Acct Symbol -> Answer     the client's GET /v1/requests/{ID}
  (define (send-lookup g a x)
    (rig-send g (acct-client a) 'GET (string-append "/v1/requests/" (rid-text x)) '() #f))

  ;; send-head : Rig Acct Header Symbol -> Answer     GET /v1/nodes/{NODE}, by AUTH
  (define (send-head g a auth node)
    (rig-send g auth 'GET (node-path a node) '() #f))

  ;;; Answers

  (define (member-of j name) (let ((m (and (list? j) (assoc name j)))) (if m (cdr m) 'absent)))

  (define (code-of a) (let ((c (member-of (answer-json a) "code"))) (if (string? c) (string->symbol c) c)))

  ;; real->answer : Answer Request Symbol -> (U ClientAnswer (List 'fault Natural Any))
  ;; The answer to a copy of REQ, whose ID is X, as the reference client
  ;; takes it: (applied r e), (replay r e), (kept #f e) or (refused code
  ;; e), E whether Techo-Request-Id echoed X; R a put's, a move's or a
  ;; trash's revision, #f for a purge's (a 204) and a link's. Any other
  ;; status is (fault status code).
  (define (real->answer a req x)
    (let* ((status (answer-status a)) (j (answer-json a))
           (echo (equal? (answer-header a "techo-request-id") (rid-text x)))
           (op (request-operation req)))
      (cond ((and (= status 200) (equal? (answer-header a "techo-replayed") "true"))
             (list 'replay (member-of j "revision") echo))
            ((and (= status 200) (eq? op 'link)) (list 'kept #f echo))
            ((and (memv status '(200 201)) (memq op '(put move trash))) (list 'applied (member-of j "revision") echo))
            ((or (and (= status 201) (eq? op 'link)) (and (= status 204) (memq op '(unlink purge))))
             (list 'applied #f echo))
            ((memv status '(404 409 412)) (list 'refused (code-of a) echo))
            (else (list 'fault status (code-of a))))))

  ;; real->lookup : Answer -> (U (List 'found Natural) (List 'unknown Symbol) (List 'fault Natural Any))
  ;; GET /v1/requests/{id}'s answer as the reference client takes it.
  (define (real->lookup a)
    (case (answer-status a)
      ((200) (list 'found (member-of (answer-json a) "revision")))
      ((404) (list 'unknown (code-of a)))
      (else (list 'fault (answer-status a) (code-of a)))))

  ;; real->marked-answer : Acct Answer Request Symbol -> (U ClientAnswer (List 'fault Natural Any))
  ;; real->answer, with the answer's mark as the model writes it: its
  ;; name, left out when it is m0 ((request-client)'s marked). An answer
  ;; that shows no Techo-Mark is a fault, (fault status no-mark).
  (define (real->marked-answer a ans req x)
    (let ((m (real->answer ans req x)) (name (answer-mark-name a ans)))
      (cond ((eq? (car m) 'fault) m)
            ((not name) (list 'fault (answer-status ans) 'no-mark))
            (else (marked m name)))))

  ;; real->marked-lookup : Acct Answer -> (U (List 'found Natural [Mark]) (List 'unknown Symbol [Mark])
  ;;                                        (List 'fault Natural Any))
  ;; real->lookup with the answer's mark as the model's server writes it,
  ;; third, left out when m0; no Techo-Mark is a fault.
  (define (real->marked-lookup a ans)
    (let ((l (real->lookup ans)) (name (answer-mark-name a ans)))
      (cond ((eq? (car l) 'fault) l)
            ((not name) (list 'fault (answer-status ans) 'no-mark))
            ((eq? name start-mark) l)
            (else (append l (list name))))))

  ;; real->head : Acct Answer -> (U Head #f (List 'fault Natural Any))
  ;; GET /v1/nodes/{id}'s answer as a Head, (rev content state parent);
  ;; #f for its 404.
  (define (real->head a ans)
    (case (answer-status ans)
      ((200) (let* ((j (answer-json ans)) (p (member-of j "parent")))
               (list (member-of j "revision") (text-content (member-of j "body"))
                     (string->symbol (member-of j "state"))
                     (if (string? p) (node-sym a (uuid-bytes p)) #f))))
      ((404) #f)
      (else (list 'fault (answer-status ans) (code-of ans)))))

  ;; View = (List status code replayed echo revision node-revision request seq)
  ;;   what layer 2 compares of an answer to a write: the status; the
  ;;   code, null below 400; Techo-Replayed's value or #f; Techo-Request-Id's
  ;;   or #f; the revision a put, a move or a trash made, or a replay's
  ;;   item's (null for any other); a replay's item's node's revision (null once
  ;;   purged, and for any other answer); a replay's item's request and
  ;;   seq (null for any other)

  ;; answer-view : Answer Request -> View     the real answer's
  (define (answer-view a req)
    (let* ((status (answer-status a)) (j (answer-json a))
           (replayed (answer-header a "techo-replayed"))
           (node (member-of j "node")))
      (list status
            (if (>= status 400) (member-of j "code") 'null)
            replayed
            (answer-header a "techo-request-id")
            (cond (replayed (member-of j "revision"))
                  ((and (memv status '(200 201)) (memq (request-operation req) '(put move trash))) (member-of j "revision"))
                  (else 'null))
            (if (and replayed (list? node)) (member-of node "revision") 'null)
            (if replayed (member-of j "request") 'null)
            (if replayed (member-of j "seq") 'null))))

  (define (applied-status req)
    (case (request-operation req)
      ((put) (if (eq? (request-pre req) 'create) 201 200))
      ((move trash) 200)
      ((link) 201)
      ((unlink purge) 204)
      (else (assertion-violation 'applied-status "no such operation" req))))

  (define (code-status code)
    (case code ((not_found unknown_request) 404) ((precondition_failed restored) 412) (else 409)))

  ;; model-answer-view : ClientAnswer Request Symbol (U Natural 'null) (U Natural 'null) -> View
  ;; The model's answer to a copy of REQ, whose ID is X, as the real one's
  ;; view should read: NODE-REV the node's revision as a replay's item
  ;; shows it, SEQ the seq of the model's row that holds X.
  (define (model-answer-view m req x node-rev seq)
    (let ((kind (car m)) (arg (cadr m)) (echo (and (caddr m) (rid-text x))))
      (case kind
        ((applied) (list (applied-status req) 'null #f echo (or arg 'null) 'null 'null 'null))
        ((replay) (list 200 'null "true" echo arg node-rev (rid-text x) seq))
        ((kept) (list 200 'null #f echo 'null 'null 'null 'null))
        ((refused) (list (code-status arg) (symbol->string arg) #f echo 'null 'null 'null 'null))
        (else (assertion-violation 'model-answer-view "no such answer" m)))))

  ;; LookupView = (List status code revision node-revision seq)
  ;;   the item's seq on a 200, null on any other

  ;; lookup-view : Answer -> LookupView
  (define (lookup-view a)
    (let* ((status (answer-status a)) (j (answer-json a)) (node (member-of j "node")))
      (list status
            (if (>= status 400) (member-of j "code") 'null)
            (if (= status 200) (member-of j "revision") 'null)
            (if (= status 200) (if (list? node) (member-of node "revision") 'null) 'null)
            (if (= status 200) (member-of j "seq") 'null))))

  ;; model-lookup-view : (U (List 'found Natural) (List 'unknown Symbol)) (U Natural 'null) (U Natural 'null)
  ;;                     -> LookupView
  ;; NODE-REV and SEQ as model-answer-view's.
  (define (model-lookup-view m node-rev seq)
    (if (eq? (car m) 'found)
        (list 200 'null (cadr m) node-rev seq)
        (list (code-status (cadr m)) (symbol->string (cadr m)) 'null 'null 'null)))

  ;;; The file, in the model's names

  ;; changes-of : Tx Acct -> (Listof (List Natural Symbol String Natural (U String #f) (U Symbol #f) (U Symbol #f)))
  ;; The run's change rows by seq: seq, node, op, revision, a link's type
  ;; and target, and the ID on it (#f for none).
  (define (changes-of tx a)
    (map (lambda (r)
           (let ((type (vector-ref r 4)) (target (vector-ref r 5)) (req (vector-ref r 6)))
             (list (vector-ref r 0) (node-sym a (vector-ref r 1)) (vector-ref r 2) (vector-ref r 3)
                   (and (string? type) type) (and (bytevector? target) (node-sym a target))
                   (and (bytevector? req) (rid-sym req)))))
         (tx-query tx "SELECT seq, node, op, revision, type, target, request FROM changes WHERE owner = ? ORDER BY seq"
                   (acct-owner a))))

  ;; nodes-of : Tx Acct (Listof Symbol) -> (Listof (List Symbol (U Natural #f) (U Symbol #f) (U Symbol #f)))
  ;; Each of SYMS's row: its revision, state and parent; #f, #f, #f for
  ;; none.
  (define (nodes-of tx a syms)
    (map (lambda (sym)
           (let ((rows (tx-query tx "SELECT revision, state, parent FROM nodes WHERE owner = ? AND id = ?"
                                 (acct-owner a) (node-bytes a sym))))
             (if (null? rows)
                 (list sym #f #f #f)
                 (let ((r (car rows)))
                   (list sym (vector-ref r 0) (string->symbol (vector-ref r 1))
                         (and (bytevector? (vector-ref r 2)) (node-sym a (vector-ref r 2))))))))
         syms))

  ;; links-of : Tx Acct -> (Listof (List Symbol String Symbol))     sorted as the model sorts them
  (define (links-of tx a)
    (list-sort datum<?
               (map (lambda (r) (list (node-sym a (vector-ref r 0)) (vector-ref r 1) (node-sym a (vector-ref r 2))))
                    (tx-query tx "SELECT source, type, target FROM links WHERE owner = ?" (acct-owner a)))))

  ;; real-changes : Rig Acct -> (Listof ...)     changes-of, in a read job of its own
  (define (real-changes g a) (rig-read g (lambda (tx) (changes-of tx a))))

  ;; real-state : Rig Acct (Listof Symbol) -> (List Nodes Links Changes)
  ;; nodes-of SYMS, links-of and changes-of, in one read job.
  (define (real-state g a syms)
    (rig-read g (lambda (tx)
                  (let* ((nodes (nodes-of tx a syms)) (links (links-of tx a)) (changes (changes-of tx a)))
                    (list nodes links changes)))))

  ;; real-live : Rig Acct -> (Listof Symbol)
  ;; The run's nodes that are made and not purged, as a head reads them.
  (define (real-live g a)
    (rig-read g (lambda (tx)
                  (map (lambda (r) (node-sym a (vector-ref r 0)))
                       (tx-query tx "SELECT id FROM nodes WHERE owner = ? AND state <> 'purged'" (acct-owner a))))))

  ;; real-newest : Rig Acct -> Natural     the run's newest seq, 0 for none
  (define (real-newest g a)
    (rig-read g
              (lambda (tx)
                (vector-ref (car (tx-query tx "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" (acct-owner a)))
                            0))))
)
