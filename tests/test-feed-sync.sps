#!r6rs
;;; The feed's sync suite (slice 8, task 3): a simulated client that
;;; follows the plan's "The client's rules, corrected" to the letter,
;;; against the real routes (make-app inside wrap-server, raw HTTP through
;;; circuit's test host) on a real database file behind the test doorway,
;;; while another device of the same account writes at random between the
;;; client's requests: creates on both sides of the scan, replaces,
;;; restores, a Task's commands, moves and bulk moves, a tag's rename and
;;; removal, the five state changes, purges, links and unlinks. Seeded.
;;;
;;;   1. two clients: the issue's (#21: a start cursor, a scan of the
;;;      active nodes with a body GET and a links GET each, the replay from
;;;      the start cursor, the poll) and a replay from no after (E2); each
;;;      without crashes and with them (part of a page applied, the
;;;      checkpoint lost, the replay resumed from the cursor saved)
;;;   2. a restore: the file copied with the doorway closed, more written
;;;      and paged into, the copy put back, other changes written; the
;;;      client's next page is 410, and after the rule 7 rebuild it
;;;      converges. A raw copy keeps the file's restore mark (slice 9a), so
;;;      the 410 is the digest's alone
;;;   2b. slice 8's three windows (E5): a backup taken after the page
;;;      whose cursor the client saved, then the client reads on (a page
;;;      applied and crashed, the bodies for a page, a first sync's scan),
;;;      then the backup put back: by a raw copy the cursor stays good (the
;;;      window), by `techo restore` (slice 9a) it is 410, and the client
;;;      converges
;;;   3. old link rows, their type and target NULL as before migration 9:
;;;      the client reads the source's links
;;;   4. rule 5 on its own: a node archived with a link before the scan and
;;;      unarchived after it, met first by its unarchive
;;;
;;; The oracle is the DATABASE, read with SQL, never the routes: at the end
;;; of a run, the client's copy must hold every active node of the
;;; account, whole (kind, title, body, tags, props, parent, revision), and
;;; no other as active; and its links whose source it holds as active must
;;; be the account's links whose source is active.
;;;
;;; The client holds every node it has met, in any state (a Held: the node
;;; as the list shows it, its body and the revision of the answer the body
;;; came from, the snapshot an item last gave, and whether its out-links
;;; are known), and a graph of edges. It shows active nodes, so it fetches
;;; a body for an active node only. A crash keeps what was applied (the
;;; client's own store) and loses the checkpoint.
;;;
;;; Trials: TECHO_FEED_SYNC_TRIALS (default 30) a client and crash setting,
;;; the restore and the old link rows each half as many; seeds from
;;; TECHO_FEED_SYNC_SEED (default 1). Set them inside the container
;;; (traps.md). Its files are under build/test-feed-sync/<unique>/.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) format real-time getenv current-directory)
        (only (chez-sodium) random-bytes)
        (only (techo files) sync-directory!)
        (only (techo restore) restore!)
        (techo-testing)
        (only (http-support) exchange answer-status answer-json fresh-dir in-host step-clock byte-sequence
              bearer)
        (only (jsonparse easy) json->string string->json)
        (only (techo doorway) make-test-doorway db-read db-write doorway-stop-readers! doorway-stop-writer!
              tx-query tx-query-row tx-execute!)
        (only (techo migrations) migrations)
        (only (techo db) migrate!)
        (only (techo app) make-app wrap-server)
        (only (techo store) insert-account! insert-key!)
        (only (techo keys) key-secret)
        (only (techo auth) key-hash))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw: a run's seed and
;; what broke, so it can be run again.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (memq (test-result-kind r) '(fail xpass))
        (let ((out (current-output-port)))
          (put-string out "  expected: ") (write (test-result-ref r 'expected-value) out) (newline out)
          (put-string out "  actual:   ") (write (test-result-ref r 'actual-value) out) (newline out)
          (flush-output-port out))))))

(define started (real-time))

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (env-number name default)
  (let* ((s (getenv name)) (n (and s (string->number s))))
    (if (and n (integer? n) (> n 0)) n default)))

(define trials (env-number "TECHO_FEED_SYNC_TRIALS" 30))
(define first-seed (env-number "TECHO_FEED_SYNC_SEED" 1))

(test-begin "feed-sync")

;;; Helpers

(define (from-to a b) (if (> a b) '() (cons a (from-to (+ a 1) b))))
(define (take* xs n) (if (or (null? xs) (= n 0)) '() (cons (car xs) (take* (cdr xs) (- n 1)))))
(define (join strings sep)
  (if (null? strings) "" (fold-left (lambda (acc s) (string-append acc sep s)) (car strings) (cdr strings))))

;; member-or : Any String Any -> Any     J's member NAME, or OTHER
(define (member-or j name other)
  (let ((p (and (list? j) (assoc name j)))) (if p (cdr p) other)))

;; sorted-json : Any -> Any     an object's members by name, each object inside it too
(define (sorted-json j)
  (if (and (list? j) (for-all (lambda (p) (and (pair? p) (string? (car p)))) j))
      (list-sort (lambda (x y) (string<? (car x) (car y))) (map (lambda (p) (cons (car p) (sorted-json (cdr p)))) j))
      j))

(define hex-digits "0123456789abcdef")

;; hex-of : Bytevector -> String     lower case
(define (hex-of bv)
  (apply string-append
         (map (lambda (b) (string (string-ref hex-digits (div b 16)) (string-ref hex-digits (mod b 16))))
              (bytevector->u8-list bv))))

;; id-text : Bytevector -> String     8-4-4-4-12, lower case, as the API prints an id
(define (id-text bv)
  (let ((h (hex-of bv)))
    (string-append (substring h 0 8) "-" (substring h 8 12) "-" (substring h 12 16) "-" (substring h 16 20) "-"
                   (substring h 20 32))))

;;; Randomness: xorshift32, seeded, as the models have it. Every draw is
;;; sequenced by a let*: Chez's order of arguments is unspecified.

(define mask32 #xFFFFFFFF)
(define (xorshift32 x)
  (let* ((x (bitwise-and mask32 (bitwise-xor x (bitwise-arithmetic-shift-left x 13))))
         (x (bitwise-xor x (bitwise-arithmetic-shift-right x 17)))
         (x (bitwise-and mask32 (bitwise-xor x (bitwise-arithmetic-shift-left x 5)))))
    x))
(define (make-rng seed)
  (let ((x (let ((s (bitwise-and mask32 (+ (* (+ seed 1) 2654435761) 12345)))) (if (= s 0) 1 s))))
    (for-each (lambda (i) (set! x (xorshift32 x))) (from-to 1 8))
    (lambda () (set! x (xorshift32 x)) x)))
(define (below rng n) (mod (rng) n))
(define (pick rng xs) (list-ref xs (below rng (length xs))))
(define (chance? rng n) (= 0 (below rng n)))
(define (weighted rng options)
  (let loop ((r (below rng (apply + (map car options)))) (os options))
    (if (< r (caar os)) (cdar os) (loop (- r (caar os)) (cdr os)))))

;;; The server: a real file, the test doorway, the whole stack

(define dir (attempt (lambda () (fresh-dir "test-feed-sync"))))

(define account (make-bytevector 16 #xA1))
(define (key-id n) (make-bytevector 16 n))
(define (secret-of n) (key-secret (make-bytevector 32 n)))
(define client-auth (bearer (secret-of 1)))
(define device-auth (bearer (secret-of 2)))

;; Server: the file, its doorway (#f while it is closed), the handler over
;; it, and the wall clock and a count of requests: the clock only goes
;; forward, across a restore too.
(define-record-type server (fields path (mutable doorway) (mutable handler) now))

;; open-doorway! : Server -> Void     a doorway on the file as it is, and a fresh stack over it
(define (open-doorway! s)
  (let* ((d (make-test-doorway (server-path s) migrations 100))
         (clock (step-clock 0 1)))
    (server-doorway-set! s d)
    (server-handler-set! s (wrap-server (make-app (lambda (job) (db-read d job)) (lambda (job) (db-write d job))
                                                  (lambda () (vector-ref (server-now s) 0)) (byte-sequence) clock)
                                        (lambda (line) #f) 10000 clock))))

;; close-doorway! : Server -> Void     readers stop before the writer (traps.md)
(define (close-doorway! s)
  (let ((d (server-doorway s)))
    (when d
      (guard (e (#t #f)) (doorway-stop-readers! d))
      (guard (e (#t #f)) (doorway-stop-writer! d))
      (server-doorway-set! s #f))))

(define (remove-file! p) (when (file-exists? p) (delete-file p)))

;; new-server : String -> Server
;; NAME migrated afresh, one account with two keys: 1 the client's device,
;; 2 the other device's.
(define (new-server name)
  (let ((p (string-append dir "/" name)))
    (for-each (lambda (x) (remove-file! (string-append p x))) '("" "-wal" "-shm"))
    (migrate! p migrations)
    (let ((s (make-server p #f #f (vector 1795515226123 0))))
      (open-doorway! s)
      (sql-write s (lambda (tx)
                     (insert-account! tx account "alice" "alice@example.com" "argon2id-hash-of-alice" 1000)
                     (insert-key! tx (key-id 1) account "client" (key-hash (secret-of 1)) 1100)
                     (insert-key! tx (key-id 2) account "other device" (key-hash (secret-of 2)) 1200)))
      s)))

;; sql-read, sql-write : Server (Tx -> A) -> A     one job, straight to the file: the oracle's and the seed's
(define (sql-read s job) (in-host (lambda () (db-read (server-doorway s) job))))
(define (sql-write s job) (in-host (lambda () (db-write (server-doorway s) job))))

;; ask : Server Header Symbol String [String] -> Answer
;; One request through the stack, the wall clock moved on 0, 1 or 2 ms
;; first, by the count of requests (two in one millisecond happen).
(define ask
  (case-lambda
    ((s auth method target) (ask s auth method target #f '()))
    ((s auth method target body headers)
     (let ((now (server-now s)))
       (vector-set! now 1 (+ 1 (vector-ref now 1)))
       (vector-set! now 0 (+ (vector-ref now 0) (mod (vector-ref now 1) 3)))
       (exchange (server-handler s) method target
                 (append (list auth) (if body (list (cons "Content-Type" "application/json")) '()) headers)
                 body)))))

;; copy-file! : String String -> Void     FROM's bytes as TO (an empty file stays empty: traps.md)
(define (copy-file! from to)
  (let ((bv (call-with-port (open-file-input-port from) get-bytevector-all)))
    (remove-file! to)
    (call-with-port (open-file-output-port to)
      (lambda (p) (unless (eof-object? bv) (put-bytevector p bv))))))

;;; The other device: random writes, by the routes, as key 2

;; World : what the device reads of the file to aim its writes (never the
;; client's): each live node (id kind state revision parent), each node's
;; snapshots' revisions, the links (source type target), the tags in use.
(define-record-type world (fields nodes snaps links tags))

(define (world-of s)
  (sql-read s (lambda (tx)
                (make-world
                 (map vector->list
                      (tx-query tx (string-append "SELECT id, kind, state, revision, parent FROM nodes"
                                                  " WHERE owner = ? AND state <> 'purged' ORDER BY id")
                                account))
                 (map vector->list (tx-query tx "SELECT node, revision FROM revisions ORDER BY node, revision"))
                 (map vector->list (tx-query tx "SELECT source, type, target FROM links WHERE owner = ?" account))
                 (map (lambda (r) (vector-ref r 0))
                      (tx-query tx "SELECT DISTINCT tag FROM node_tags WHERE owner = ? ORDER BY tag" account))))))

(define (n-id n) (list-ref n 0))
(define (n-kind n) (list-ref n 1))
(define (n-state n) (list-ref n 2))
(define (n-rev n) (list-ref n 3))
(define (n-parent n) (let ((p (list-ref n 4))) (and (bytevector? p) p)))

;; fresh-id : Rng -> Bytevector     a random v7 id: so a create lands on either side of the scan
(define (fresh-id rng)
  (let ((bv (make-bytevector 16 0)))
    (for-each (lambda (i) (bytevector-u8-set! bv i (bitwise-and 255 (bitwise-arithmetic-shift-right (rng) 9))))
              (from-to 0 15))
    (bytevector-u8-set! bv 6 (bitwise-ior #x70 (bitwise-and (bytevector-u8-ref bv 6) #x0F)))
    (bytevector-u8-set! bv 8 (bitwise-ior #x80 (bitwise-and (bytevector-u8-ref bv 8) #x3F)))
    bv))

(define words '("apple" "pear" "fig" "kiwi" "plum" "lime" "date" "yuzu"))
(define tag-pool '("a" "b" "c" "d" "e"))

;; text-of : Rng -> String     one to four words
(define (text-of rng)
  (let* ((n (+ 1 (below rng 4))))
    (join (let loop ((i 0) (acc '())) (if (= i n) acc (loop (+ i 1) (cons (pick rng words) acc)))) " ")))

;; tags-of : Rng -> (Listof String)     none to three of the pool
(define (tags-of rng)
  (filter (lambda (t) (chance? rng 3)) tag-pool))

(define (node-path id) (string-append "/v1/nodes/" (id-text id)))
(define (match-h rev) (list (cons "If-Match" (string-append "\"" (number->string rev) "\""))))

;; doc : (U String #f) String String (U (Listof String) #f) (U Bytevector #f) -> String
;; A PUT's JSON: KIND (none for a replace), title, body, text/plain, TAGS
;; (none: the node's kept), PARENT (a create's, #f: the top level).
(define (doc kind title body tags parent)
  (json->string (append (if kind (list (cons "kind" kind)) '())
                        (list (cons "title" title) (cons "body" body) (cons "content_type" "text/plain"))
                        (if tags (list (cons "tags" (list->vector tags))) '())
                        (if parent (list (cons "parent" (id-text parent))) '()))))

;; Stats : what a run's writes and pages met, counted by name
(define (new-stats) (make-eq-hashtable))
(define (bump! stats name) (hashtable-update! stats name (lambda (n) (+ n 1)) 0))
(define (stat stats name) (hashtable-ref stats name 0))

;; device-write! : Server Rng Stats -> Void
;; One write of the other device, aimed by what the file holds: its answer
;; is counted, and a 500 counted as a fault.
(define (device-write! s rng stats)
  (let* ((w (world-of s))
         (live (world-nodes w))
         (of-state (lambda states (filter (lambda (n) (member (n-state n) states)) live)))
         (folders (filter (lambda (n) (and (string=? (n-kind n) "project") (not (string=? (n-state n) "trashed")))) live))
         (op (weighted rng (append '((18 . create) (12 . update) (5 . restore) (6 . task) (6 . move) (3 . bulk-move)
                                     (3 . rename) (2 . remove) (5 . archive) (4 . unarchive) (6 . trash) (4 . untrash)
                                     (4 . purge) (14 . link) (6 . unlink))))))
    (define (send! method target body headers)
      (let ((a (ask s device-auth method target body headers)))
        (bump! stats (string->symbol (string-append "device-" (symbol->string op) "-" (number->string (answer-status a)))))
        (when (>= (answer-status a) 500) (bump! stats 'device-fault))
        a))
    (define (any-of nodes) (and (pair? nodes) (pick rng nodes)))
    (case op
      ((create)
       (let* ((kind (weighted rng '((6 . "note") (2 . "task") (2 . "project"))))
              (parent (and (pair? folders) (chance? rng 3) (n-id (pick rng folders))))
              (title (text-of rng)) (body (text-of rng)) (tags (tags-of rng)))
         (send! 'PUT (node-path (fresh-id rng)) (doc kind title body tags parent) (list (cons "If-None-Match" "*")))))
      ((update)
       (let ((n (any-of (of-state "active" "archived"))))
         (when n
           (let* ((title (text-of rng)) (body (text-of rng)) (tags (and (chance? rng 2) (tags-of rng))))
             (send! 'PUT (node-path (n-id n)) (doc #f title body tags #f) (match-h (n-rev n)))))))
      ((restore)
       (let ((n (any-of (of-state "active" "archived"))))
         (when n
           (let ((revs (map cadr (filter (lambda (r) (bytevector=? (car r) (n-id n))) (world-snaps w)))))
             (when (pair? revs)
               (send! 'POST (string-append (node-path (n-id n)) "/revisions/" (number->string (pick rng revs)) "/restore")
                      #f (match-h (n-rev n))))))))
      ((task)
       (let ((n (any-of (filter (lambda (n) (string=? (n-kind n) "task")) (of-state "active" "archived")))))
         (when n
           (send! 'POST (string-append (node-path (n-id n)) "/" (pick rng '("done" "wontdo" "reopen"))) #f
                  (match-h (n-rev n))))))
      ((move)
       (let ((n (any-of (of-state "active" "archived"))))
         (when n
           (let ((to (and (pair? folders) (not (chance? rng 3)) (n-id (pick rng folders)))))
             (send! 'POST (string-append (node-path (n-id n)) "/move")
                    (json->string (list (cons "parent" (if (and to (not (bytevector=? to (n-id n)))) (id-text to) 'null))))
                    (match-h (n-rev n)))))))
      ((bulk-move)
       (let ((p (any-of folders)))
         (when p
           (let ((to (and (pair? folders) (chance? rng 2) (n-id (pick rng folders)))))
             (send! 'POST (string-append (node-path (n-id p)) "/move-children")
                    (json->string (list (cons "parent" (if (and to (not (bytevector=? to (n-id p)))) (id-text to) 'null))))
                    (match-h (n-rev p)))))))
      ((rename)
       (let ((from (and (pair? (world-tags w)) (pick rng (world-tags w)))))
         (when from
           (send! 'POST "/v1/tags/rename" (json->string (list (cons "from" from) (cons "to" (pick rng tag-pool)))) '()))))
      ((remove)
       (let ((t (and (pair? (world-tags w)) (pick rng (world-tags w)))))
         (when t (send! 'POST "/v1/tags/remove" (json->string (list (cons "tag" t))) '()))))
      ((archive unarchive trash untrash purge)
       (let ((n (any-of (case op
                          ((archive) (of-state "active"))
                          ((unarchive) (of-state "archived"))
                          ((trash) (of-state "active" "archived"))
                          ((untrash purge) (of-state "trashed"))))))
         (when n
           (if (eq? op 'purge)
               (send! 'DELETE (node-path (n-id n)) #f (match-h (n-rev n)))
               (send! 'POST (string-append (node-path (n-id n)) "/" (symbol->string op)) #f (match-h (n-rev n)))))))
      ((link)
       (let* ((ends (of-state "active" "archived")) (a (any-of ends)) (b (any-of ends)))
         (when (and a b (not (bytevector=? (n-id a) (n-id b))))
           (send! 'PUT (string-append (node-path (n-id a)) "/links/" (pick rng '("related" "mentions" "blocks")) "/"
                                      (id-text (n-id b)))
                  #f '()))))
      ((unlink)
       (let ((l (and (pair? (world-links w)) (pick rng (world-links w)))))
         (when l
           (send! 'DELETE (string-append (node-path (car l)) "/links/" (cadr l) "/" (id-text (caddr l))) #f '())))))))

;; writes! : Server Rng Stats Natural -> Void
;; Before a client's request: one time in three, 1 to N writes of the
;; other device (none for N 0), so the client can catch up.
(define (writes! s rng stats n)
  (let loop ((k (if (or (= n 0) (not (chance? rng 3))) 0 (+ 1 (below rng n)))))
    (when (> k 0) (device-write! s rng stats) (loop (- k 1)))))

;;; The client
;;;
;;; The plan's rules, as the client applies them (slice 8's review, "The
;;; client's rules, corrected"), each quoted where the code applies it:
;;;   1. Apply a page's items in order. An item's `node` is the node now,
;;;      so applying it again is harmless. A `link` or `unlink` item is one
;;;      edge made or removed: apply it in order too.
;;;   2. Never skip a `link` or `unlink` item by revision. Other items may
;;;      be skipped when the node is held at `node.revision` or above.
;;;   3. Fetch a body when none is held, or when `node.snapshot` is above
;;;      the `revision` of the answer the body came from.
;;;   4. `node: null`: drop the node and every link to and from it, and do
;;;      not apply that item's `link`.
;;;   5. A node first met by an item other than its `create`: read its
;;;      out-links once.
;;;   6. The first sync is done when a page is empty or its last `seq`
;;;      reaches that page's `latest.seq`. Never judge by "fewer items than
;;;      `limit`".
;;;   7. On `410`, rebuild: scan again, drop what the scan does not list,
;;;      and set unsent edits aside to send again.
;;;   8. An item's top-level `revision` is the change's. It is no `If-Match`
;;;      and no reason to skip.
;;; What the rules leave open, chosen here: a link item whose `link` is
;;; null (a row from before migration 9) names no edge, so the client reads
;;; the source's out-links, as rule 5 does; a body is fetched for a node
;;; the client holds as active (it shows no other); a GET of a node that
;;; answers 404 drops it as `node: null` does (it was purged).

;; Held: node (the node as the list shows it, no body), body and body-rev
;; (the revision of the answer it came from; #f for none), snapshot (the
;; last item's node.snapshot; #f for none), links-known? (its out-links
;; read, or met first by its create)
(define-record-type held (fields (mutable node) (mutable body) (mutable body-rev) (mutable snapshot) (mutable links-known?)))

;; Client: held (id text -> Held), graph ("source type target" -> the edge),
;; saved (the checkpoint: a cursor, or #f before any), the server, the
;; device's generator and the stats, and the page and list sizes.
(define-record-type client (fields held graph (mutable saved) server rng stats feed-limit list-limit (mutable churn)))

(define (new-client s rng stats feed-limit list-limit churn)
  (make-client (make-hashtable string-hash string=?) (make-hashtable string-hash string=?) #f s rng stats
               feed-limit list-limit churn))

(define (held-of c id) (hashtable-ref (client-held c) id #f))
(define (node-of h) (held-node h))
(define (active? h) (equal? (member-or (held-node h) "state" #f) "active"))

(define (edge-key source type target) (string-append source " " type " " target))
(define (add-edge! c source type target)
  (hashtable-set! (client-graph c) (edge-key source type target) (list source type target)))
(define (remove-edge! c source type target) (hashtable-delete! (client-graph c) (edge-key source type target)))
(define (edges c) (let-values (((ks vs) (hashtable-entries (client-graph c)))) (vector->list vs)))

;; drop-node! : Client String -> Void     the node and every edge to and from it
(define (drop-node! c id)
  (hashtable-delete! (client-held c) id)
  (for-each (lambda (e) (when (or (string=? (car e) id) (string=? (caddr e) id)) (remove-edge! c (car e) (cadr e) (caddr e))))
            (edges c)))

;; without-body : Alist -> Alist     a node's answer as the list shows it
(define (without-body j) (filter (lambda (m) (not (equal? (car m) "body"))) j))

;; get! : Client String -> Answer     one request of the client, the device's writes before it
(define (get! c target)
  (writes! (client-server c) (client-rng c) (client-stats c) (client-churn c))
  (bump! (client-stats c) 'client-requests)
  (ask (client-server c) client-auth 'GET target))

;; fetch-body! : Client String -> Void
;; GET /v1/nodes/:id: the node whole, held with its body and the revision
;; it came at; a 404 drops it (it was purged).
(define (fetch-body! c id)
  (let ((a (get! c (string-append "/v1/nodes/" id))))
    (bump! (client-stats c) 'body-fetches)
    (case (answer-status a)
      ((200) (let* ((j (answer-json a)) (h (held-of c id)) (rev (member-or j "revision" #f)))
               (if h
                   (begin (held-node-set! h (without-body j)) (held-body-set! h (member-or j "body" #f))
                          (held-body-rev-set! h rev))
                   (hashtable-set! (client-held c) id (make-held (without-body j) (member-or j "body" #f) rev #f #f)))))
      ((404) (drop-node! c id))
      (else (bump! (client-stats c) 'client-fault)))))

;; read-links! : Client String -> Void
;; GET /v1/nodes/:id/links, out, every type, page by page: the node's
;; out-edges replaced by what it lists, and marked known; a 404 drops it.
(define (read-links! c id)
  (bump! (client-stats c) 'links-reads)
  (let loop ((after #f) (got '()))
    (let ((a (get! c (string-append "/v1/nodes/" id "/links?limit=" (number->string (client-list-limit c))
                                    (if after (string-append "&after=" after) "")))))
      (case (answer-status a)
        ((200)
         (let* ((j (answer-json a))
                (page (map (lambda (i) (list id (member-or i "type" #f) (member-or (member-or i "node" #f) "id" #f)))
                           (vector->list (member-or j "items" '#()))))
                (next (member-or j "next" 'null))
                (got (append got page)))
           (if (string? next)
               (loop next got)
               (let ((h (held-of c id)))
                 (for-each (lambda (e) (when (string=? (car e) id) (remove-edge! c (car e) (cadr e) (caddr e)))) (edges c))
                 (for-each (lambda (e) (add-edge! c (car e) (cadr e) (caddr e))) got)
                 (when h (held-links-known?-set! h #t))))))
        ((404) (drop-node! c id))
        (else (bump! (client-stats c) 'client-fault))))))

;; scan! : Client -> (Listof String)
;; The scan (#21): the active nodes, page by page by next; for each listed
;; node a body GET and a links GET. Answers the ids it listed.
(define (scan! c)
  (bump! (client-stats c) 'scans)
  (let loop ((after #f) (listed '()))
    (let ((a (get! c (string-append "/v1/nodes?limit=" (number->string (client-list-limit c))
                                    (if after (string-append "&after=" after) "")))))
      (if (not (= (answer-status a) 200))
          (begin (bump! (client-stats c) 'client-fault) listed)
          (let* ((j (answer-json a))
                 (ids (map (lambda (i) (member-or i "id" #f)) (vector->list (member-or j "items" '#()))))
                 (next (member-or j "next" 'null)))
            (for-each (lambda (id)
                        (fetch-body! c id)
                        (when (held-of c id) (read-links! c id)))
                      ids)
            (if (string? next) (loop next (append listed ids)) (append listed ids)))))))

;; start! : Client -> Void
;; The issue's start: the start cursor saved from GET /v1/changes/latest,
;; then the scan.
(define (start! c)
  (let ((a (get! c "/v1/changes/latest")))
    (if (= (answer-status a) 200)
        (client-saved-set! c (member-or (answer-json a) "cursor" #f))
        (bump! (client-stats c) 'client-fault)))
  (scan! c))

;; rebuild! : Client -> Void
;; Rule 7: "On `410`, rebuild: scan again, drop what the scan does not
;; list, and set unsent edits aside to send again." The client has no
;; unsent edits. Its scan is the issue's: a start cursor, then the scan.
(define (rebuild! c)
  (bump! (client-stats c) 'rebuilds)
  (let ((a (get! c "/v1/changes/latest")))
    (if (= (answer-status a) 200)
        (client-saved-set! c (member-or (answer-json a) "cursor" #f))
        (bump! (client-stats c) 'client-fault)))
  (let ((listed (scan! c)))
    ;; "drop what the scan does not list": each node it did not list, and
    ;; each edge it did not list, the out-links of a node not listed. A
    ;; listed node's out-links are what its links GET listed, an edge to a
    ;; node the scan did not list among them (an archived one's, say).
    (for-each (lambda (id) (unless (member id listed) (hashtable-delete! (client-held c) id)))
              (vector->list (hashtable-keys (client-held c))))
    (for-each (lambda (e) (unless (member (car e) listed) (remove-edge! c (car e) (cadr e) (caddr e))))
              (edges c))))

;; apply-item! : Client Alist -> Void     one item, by the rules
(define (apply-item! c item)
  (let* ((id (member-or item "id" #f))
         (op (member-or item "op" #f))
         (node (member-or item "node" 'null))
         (link (member-or item "link" 'absent))
         (h (held-of c id)))
    (bump! (client-stats c) 'items)
    (cond
     ;; Rule 4: "`node: null`: drop the node and every link to and from
     ;; it, and do not apply that item's `link`."
     ((eq? node 'null)
      (bump! (client-stats c) 'null-items)
      (drop-node! c id))
     (else
      ;; Rule 1: "A `link` or `unlink` item is one edge made or removed:
      ;; apply it in order too." Rule 2: "Never skip a `link` or `unlink`
      ;; item by revision."
      (when (member op '("link" "unlink"))
        (bump! (client-stats c) 'link-items)
        (if (eq? link 'null)
            ;; A row from before migration 9 names no edge: the source's
            ;; out-links are read (the choice in the header).
            (begin (bump! (client-stats c) 'null-links)
                   (when h (held-links-known?-set! h #f)))
            (let ((type (member-or link "type" #f)) (target (member-or link "target" #f)))
              (if (string=? op "link") (add-edge! c id type target) (remove-edge! c id type target)))))
      ;; Rule 2: "Other items may be skipped when the node is held at
      ;; `node.revision` or above." Rule 8: "An item's top-level `revision`
      ;; is the change's. It is no `If-Match` and no reason to skip": the
      ;; node's revision decides.
      (let ((now (member-or node "revision" 0)) (snapshot (member-or node "snapshot" #f))
            (shown (filter (lambda (m) (not (equal? (car m) "snapshot"))) node)))
        (cond
         ((and h (>= (member-or (held-node h) "revision" 0) now)) (bump! (client-stats c) 'skipped))
         (h (held-node-set! h shown) (held-snapshot-set! h snapshot))
         (else
          ;; Rule 5: "A node first met by an item other than its `create`:
          ;; read its out-links once." Met by its create, its links are
          ;; all in the feed after it.
          (let ((known? (equal? op "create")))
            (unless known? (bump! (client-stats c) 'met-not-by-create))
            (hashtable-set! (client-held c) id
                            (make-held shown #f #f snapshot (and known? (not (eq? link 'null)))))))))))))

;; follow-up! : Client (Listof String) -> Void
;; After a page, for each node its items named, once: rule 3's body, and
;; rule 5's out-links (and an old link row's).
(define (follow-up! c ids)
  (for-each
   (lambda (id)
     (let ((h (held-of c id)))
       ;; Rule 3: "Fetch a body when none is held, or when
       ;; `node.snapshot` is above the `revision` of the answer the body
       ;; came from." For a node held as active.
       (when (and h (active? h)
                  (or (not (held-body-rev h))
                      (and (held-snapshot h) (> (held-snapshot h) (held-body-rev h)))))
         (fetch-body! c id))
       (let ((h (held-of c id)))
         ;; Rule 5: "read its out-links once."
         (when (and h (not (held-links-known? h)))
           (read-links! c id)))))
   (let loop ((ids ids) (seen '()))
     (cond ((null? ids) (reverse seen))
           ((member (car ids) seen) (loop (cdr ids) seen))
           (else (loop (cdr ids) (cons (car ids) seen)))))))

;; page! : Client Boolean -> (U 'empty 'caught-up 'more 'expired 'crashed 'fault)
;; One page of the feed after the checkpoint: on 410 rule 7's rebuild; on a
;; page, its items applied in order and the follow-ups made, then the
;; checkpoint saved. CRASH? may crash it: part of the page applied, the
;; follow-ups maybe made, the checkpoint lost.
(define (page! c crash?)
  (let* ((saved (client-saved c))
         (a (get! c (string-append "/v1/changes?limit=" (number->string (client-feed-limit c))
                                   (if saved (string-append "&after=" saved) ""))))
         (stats (client-stats c)))
    (bump! stats 'pages)
    (case (answer-status a)
      ((410) (bump! stats 'expired) (rebuild! c) 'expired)
      ((200)
       (let* ((j (answer-json a))
              (items (vector->list (member-or j "items" '#())))
              (latest (member-or (member-or j "latest" #f) "seq" #f))
              (rng (client-rng c))
              (crash (and crash? (pair? items) (chance? rng 4)))
              (applied (if crash (take* items (below rng (length items))) items)))
         ;; Rule 1: "Apply a page's items in order."
         (for-each (lambda (i) (apply-item! c i)) applied)
         (when (or (not crash) (chance? rng 2))
           (follow-up! c (map (lambda (i) (member-or i "id" #f)) applied)))
         (cond
          (crash (bump! stats 'crashes) 'crashed)
          (else
           (client-saved-set! c (member-or j "cursor" #f))
           ;; Rule 6: "The first sync is done when a page is empty or its
           ;; last `seq` reaches that page's `latest.seq`. Never judge by
           ;; "fewer items than `limit`"."
           (cond ((null? items) 'empty)
                 ((>= (member-or (car (reverse items)) "seq" 0) latest) 'caught-up)
                 (else 'more))))))
      (else (bump! stats 'client-fault) 'fault))))

;; replay! : Client Boolean Natural -> (U 'caught-up 'gave-up)
;; Pages until rule 6 says done, at most LIMIT pages.
(define (replay! c crash? limit)
  (let loop ((k 0))
    (if (>= k limit)
        'gave-up
        (if (memq (page! c crash?) '(empty caught-up)) 'caught-up (loop (+ k 1))))))

;; quiet! : Client Boolean -> Boolean
;; The device stops; the client polls until a page is empty ("an empty
;; page means caught up at that moment"), at most 400 pages. Whether it
;; got there. The device's churn is put back after.
(define (quiet! c crash?)
  (let ((churn (client-churn c)))
    (client-churn-set! c 0)
    (let loop ((k 0))
      (cond ((>= k 400) (client-churn-set! c churn) #f)
            ((eq? (page! c crash?) 'empty) (client-churn-set! c churn) #t)
            (else (loop (+ k 1)))))))

;; cursor-newest : (U String #f) -> (U Natural #f)
;; A cursor's second 16 digits, the newest seq its page saw: the test peeks
;; at the format (64 hex digits, resume, newest, digest, mark), a client
;; never.
(define (cursor-newest c)
  (and (string? c) (= (string-length c) 64) (string->number (substring c 16 32) 16)))

;; cursor-mark : (U String #f) -> (U Natural #f)     a cursor's last 16 digits, the file's mark
(define (cursor-mark c)
  (and (string? c) (= (string-length c) 64) (string->number (substring c 48 64) 16)))

;;; The oracle: the database, by SQL

;; db-copy : Server -> (Listof (List ...))
;; Every active node of the account, by id: id, kind, title, props (parsed,
;; a Task's status TODO when none is stored: the plan's P9), parent,
;; revision, tags, body (its newest snapshot's).
(define (db-copy s)
  (sql-read s (lambda (tx)
                (map (lambda (r)
                       (let* ((id (vector-ref r 0))
                              (kind (vector-ref r 1))
                              (props (string->json (vector-ref r 3)))
                              (props (if (and (string=? kind "task") (not (assoc "status" props)))
                                         (cons (cons "status" "TODO") props)
                                         props)))
                         (list (id-text id) kind (vector-ref r 2) (sorted-json props)
                               (let ((p (vector-ref r 4))) (if (bytevector? p) (id-text p) #f))
                               (vector-ref r 5)
                               (map (lambda (t) (vector-ref t 0))
                                    (tx-query tx "SELECT tag FROM node_tags WHERE owner = ? AND node = ? ORDER BY tag" account id))
                               (vector-ref r 6))))
                     (tx-query tx (string-append "SELECT n.id, n.kind, n.title, n.props, n.parent, n.revision,"
                                                 " (SELECT body FROM revisions r WHERE r.node = n.id ORDER BY r.revision DESC LIMIT 1)"
                                                 " FROM nodes n WHERE n.owner = ? AND n.state = 'active' ORDER BY n.id")
                               account)))))

;; db-graph : Server -> (Listof (List String String String))
;; The account's links whose source is active, sorted.
(define (db-graph s)
  (sort-edges
   (sql-read s (lambda (tx)
                 (map (lambda (r) (list (id-text (vector-ref r 0)) (vector-ref r 1) (id-text (vector-ref r 2))))
                      (tx-query tx (string-append "SELECT l.source, l.type, l.target FROM links l CROSS JOIN nodes n"
                                                  " WHERE l.owner = ? AND n.owner = l.owner AND n.id = l.source AND n.state = 'active'")
                                account))))))

(define (sort-edges es) (list-sort (lambda (x y) (string<? (join x " ") (join y " "))) es))

;; client-copy : Client -> (Listof (List ...))     the nodes it holds as active, as db-copy writes them
(define (client-copy c)
  (list-sort (lambda (x y) (string<? (car x) (car y)))
             (map (lambda (p)
                    (let* ((id (car p)) (h (cdr p)) (n (held-node h)))
                      (list id (member-or n "kind" #f) (member-or n "title" #f) (sorted-json (member-or n "props" #f))
                            (let ((x (member-or n "parent" 'null))) (if (string? x) x #f))
                            (member-or n "revision" #f)
                            (let ((t (member-or n "tags" #f))) (if (vector? t) (vector->list t) t))
                            (held-body h))))
                  (filter (lambda (p) (active? (cdr p)))
                          (let-values (((ks vs) (hashtable-entries (client-held c))))
                            (map cons (vector->list ks) (vector->list vs)))))))

;; graph-of : Client -> (Listof (List String String String))     its edges whose source it holds as active
(define (graph-of c)
  (sort-edges (filter (lambda (e) (let ((h (held-of c (car e)))) (and h (active? h)))) (edges c))))

;; breaks : Server Client -> (Listof (Pair Symbol Any))
;; nodes where the copy is not the file's active nodes whole; links where
;; the graph is not the file's: each with the first two rows the file has
;; and the copy has not, and the first two the copy has and the file has not.
(define (breaks s c)
  (let ((diff (lambda (name want got)
                (if (equal? want got)
                    '()
                    (list (list name (take* (filter (lambda (x) (not (member x got))) want) 2)
                                (take* (filter (lambda (x) (not (member x want))) got) 2)))))))
    (append (diff 'nodes (db-copy s) (client-copy c))
            (diff 'links (db-graph s) (graph-of c)))))

;;; Runs

;; Outcome : seed, what broke ('() for none), the stats, an extra list
(define-record-type outcome (fields seed broke stats extra))

;; sync-run : Natural Symbol Boolean -> Outcome
;; One run: a fresh file; 30 to 79 writes of the device first; then MODE's
;; client, issue (start cursor, scan, replay) or zero (replay from no
;; after), CRASH? crashing one page in four; 30 replay pages with up to 2
;; writes of the device before each request; then the device stops and
;; the client polls until an empty page. Held to the file.
(define (sync-run seed mode crash?)
  (let* ((rng (make-rng seed))
         (stats (new-stats))
         (s (new-server (format "sync-~a-~a-~a.db" mode (if crash? "crash" "plain") seed))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ((k (+ 30 (below rng 50)))) (when (> k 0) (device-write! s rng stats) (loop (- k 1))))
        (let* ((feed-limit (pick rng '(2 5 13)))
               (list-limit (pick rng '(3 7 20)))
               (c (new-client s rng stats feed-limit list-limit 2)))
          (when (eq? mode 'issue) (start! c))
          (let ((first (replay! c crash? 400)))
            (let loop ((k 0)) (when (< k 30) (page! c crash?) (loop (+ k 1))))
            (let ((quiet (quiet! c crash?)))
              (make-outcome seed (append (if (eq? first 'caught-up) '() '(first-sync)) (if quiet '() '(quiet))
                                         (breaks s c))
                            stats '())))))
      (lambda () (close-doorway! s)))))

;; restore-run : Natural -> Outcome
;; A restore: writes; the issue's client syncs and is caught up; the
;; doorway closed, the file copied, the doorway opened; 3 to 8 creates
;; and writes the client pages into (its last page's latest above the
;; copy's newest seq); closed, the copy put back, opened; other changes,
;; more rows than were lost (an odd seed) or one (an even one); the
;; client's next page must be 410, and after the rebuild and the poll it
;; must hold the restored file's nodes and links. Extra: the copy's
;; newest seq, the newest the client paged to, the next page's status,
;; and whether the file's restore mark, by SQL, is the same before the
;; copy and once it is put back, and is the one the client's cursor held
;; (a raw copy keeps it: the 410 is the digest's).
(define (restore-run seed)
  (let* ((rng (make-rng (+ seed 500000)))
         (stats (new-stats))
         (name (format "restore-~a.db" seed))
         (s (new-server name))
         (backup (string-append (server-path s) ".copy")))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ((k (+ 30 (below rng 30)))) (when (> k 0) (device-write! s rng stats) (loop (- k 1))))
        (let ((c (new-client s rng stats (pick rng '(2 5 13)) (pick rng '(3 7 20)) 1)))
          (start! c)
          (replay! c #f 400)
          (quiet! c #f)
          (let* ((newest (lambda () (sql-read s (lambda (tx) (vector-ref (tx-query-row tx "SELECT coalesce(max(seq), 0) FROM changes WHERE owner = ?" account) 0)))))
                 (mark (lambda () (sql-read s (lambda (tx) (vector-ref (tx-query-row tx "SELECT mark FROM restores WHERE id = 1") 0)))))
                 (mark-before (mark)))
            (close-doorway! s)
            (let ((left (filter (lambda (x) (file-exists? (string-append (server-path s) x))) '("-wal" "-shm"))))
              (copy-file! (server-path s) backup)
              (open-doorway! s)
              (let* ((b (newest))
                     (lost (+ 3 (below rng 6))))
                ;; more writes, each a create first, so each makes a row; the client pages into them
                (let loop ((k lost))
                  (when (> k 0)
                    (let ((id (fresh-id rng)))
                      (ask s device-auth 'PUT (node-path id) (doc "note" (text-of rng) (text-of rng) '() #f)
                           (list (cons "If-None-Match" "*"))))
                    (loop (- k 1))))
                (quiet! c #f)
                (let ((paged (cursor-newest (client-saved c)))
                      (held (cursor-mark (client-saved c))))
                  (close-doorway! s)
                  (for-each (lambda (x) (remove-file! (string-append (server-path s) x))) '("-wal" "-shm"))
                  (copy-file! backup (server-path s))
                  (open-doorway! s)
                  ;; other changes: more rows than were lost, or one
                  (let loop ((k (if (odd? seed) (+ lost 2) 1)))
                    (when (> k 0)
                      (ask s device-auth 'PUT (node-path (fresh-id rng)) (doc "task" (text-of rng) (text-of rng) '("e") #f)
                           (list (cons "If-None-Match" "*")))
                      (loop (- k 1))))
                  (let* ((next (page! c #f))
                         (done (replay! c #f 400))
                         (quiet (quiet! c #f)))
                    (make-outcome seed (append (if (eq? next 'expired) '() '(no-410))
                                               (if (and (eq? done 'caught-up) quiet) '() '(quiet))
                                               (if (null? left) '() '(wal-left))
                                               (breaks s c))
                                  stats (list b paged next (and (equal? mark-before (mark)) (equal? held mark-before)))))))))))
      (lambda () (close-doorway! s)))))

;; absolute : String -> String     a relative path from the current directory
(define (absolute p) (if (char=? (string-ref p 0) #\/) p (string-append (current-directory) "/" p)))

;; window-run : Natural Symbol Symbol -> (List Status Any)
;; One of slice 8's three windows (E5). Writes; then, by WINDOW:
;;   crashed     the client syncs and is caught up, its cursor saved; the
;;               backup; creates; the client applies the next page and
;;               crashes before it saves the cursor
;;   bodies      the same, caught up; the backup; creates; the client
;;               fetches the body of every active node it holds
;;   first-sync  the start cursor saved from latest; the backup; creates;
;;               the scan
;; The backup is the file copied with the doorway closed, its mark in it.
;; It is put back with the doorway closed, by HOW: raw, the copy over the
;; file, the -wal and -shm removed; command, `techo restore`'s procedure,
;; which writes a new mark. Answers the status of the client's next page
;; after the saved cursor, and, for command, what breaks after rule 7's
;; rebuild and the poll (#f for raw: the window is what may break).
(define (window-run seed window how)
  (let* ((rng (make-rng (+ seed 700000)))
         (stats (new-stats))
         (s (new-server (format "window-~a-~a-~a.db" window how seed)))
         (backup (string-append (server-path s) ".backup")))
    (define (take-backup!)
      (close-doorway! s)
      (copy-file! (server-path s) backup)
      (open-doorway! s))
    (define (creates!)
      (let loop ((k 3))
        (when (> k 0)
          (ask s device-auth 'PUT (node-path (fresh-id rng)) (doc "note" (text-of rng) (text-of rng) '() #f)
               (list (cons "If-None-Match" "*")))
          (loop (- k 1)))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ((k (+ 20 (below rng 20)))) (when (> k 0) (device-write! s rng stats) (loop (- k 1))))
        (let ((c (new-client s rng stats 5 7 0)))
          (case window
            ((first-sync)
             (client-saved-set! c (member-or (answer-json (ask s client-auth 'GET "/v1/changes/latest")) "cursor" #f))
             (take-backup!) (creates!) (scan! c))
            ((bodies)
             (start! c) (replay! c #f 400) (quiet! c #f)
             (take-backup!) (creates!)
             (for-each (lambda (n) (fetch-body! c (car n))) (client-copy c)))
            ((crashed)
             (start! c) (replay! c #f 400) (quiet! c #f)
             (take-backup!) (creates!)
             (let ((saved (client-saved c)))
               (page! c #f)
               (client-saved-set! c saved))))
          (close-doorway! s)
          (case how
            ((raw)
             (for-each (lambda (x) (remove-file! (string-append (server-path s) x))) '("-wal" "-shm"))
             (copy-file! backup (server-path s)))
            ((command)
             (let-values (((status out err) (restore! backup (absolute (server-path s)) migrations
                                                      (lambda () 1795515226123) random-bytes sync-directory!)))
               (unless (= status 0) (error 'window-run "techo restore failed" err)))))
          (open-doorway! s)
          (let ((next (answer-status (ask s client-auth 'GET (string-append "/v1/changes?limit=5&after=" (client-saved c))))))
            (if (eq? how 'raw)
                (list next #f)
                (begin (page! c #f) (quiet! c #f) (list next (breaks s c)))))))
      (lambda () (close-doorway! s)))))

;; old-links-run : Natural Symbol -> Outcome
;; Links made and removed by the device, then every link and unlink row's
;; type and target set NULL by SQL, as rows from before migration 9; then
;; MODE's client, as sync-run's, with no crash. For the issue's client
;; the start cursor is taken first, so the old rows are in its replay;
;; only the rows after its newest seq are set NULL. The digest covers
;; type and target (slice 9a), so a row changed under a cursor bound to it
;; expires the cursor, which no file from before migration 9 does: its
;; old rows were NULL before any cursor saw them.
(define (old-links-run seed mode)
  (let* ((rng (make-rng (+ seed 900000)))
         (stats (new-stats))
         (s (new-server (format "old-links-~a-~a.db" mode seed))))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let* ((c (new-client s rng stats (pick rng '(2 5 13)) (pick rng '(3 7 20)) 1))
               (start (and (eq? mode 'issue)
                           (begin (let loop ((k 8)) (when (> k 0) (device-write! s rng stats) (loop (- k 1))))
                                  (member-or (answer-json (ask s client-auth 'GET "/v1/changes/latest")) "cursor" #f)))))
          (let loop ((k (+ 40 (below rng 30))))
            (when (> k 0)
              (let ((w (world-of s)))
                ;; one write in two a link or an unlink, so there are many
                (if (and (chance? rng 2) (>= (length (world-nodes w)) 2))
                    (let* ((ends (filter (lambda (n) (not (string=? (n-state n) "trashed"))) (world-nodes w)))
                           (a (and (pair? ends) (pick rng ends))) (b (and (pair? ends) (pick rng ends))))
                      (if (and a b (not (bytevector=? (n-id a) (n-id b))))
                          (if (and (pair? (world-links w)) (chance? rng 3))
                              (let ((l (pick rng (world-links w))))
                                (ask s device-auth 'DELETE (string-append (node-path (car l)) "/links/" (cadr l) "/" (id-text (caddr l)))))
                              (ask s device-auth 'PUT (string-append (node-path (n-id a)) "/links/" (pick rng '("related" "blocks")) "/"
                                                                     (id-text (n-id b)))))
                          (device-write! s rng stats)))
                    (device-write! s rng stats)))
              (loop (- k 1))))
          (sql-write s (lambda (tx)
                         (tx-execute! tx "UPDATE changes SET type = NULL, target = NULL WHERE owner = ? AND op IN ('link', 'unlink') AND seq > ?"
                                      account (or (cursor-newest start) 0))))
          (when (eq? mode 'issue)
            (client-saved-set! c start)
            (scan! c))
          (let* ((done (replay! c #f 400)) (quiet (quiet! c #f)))
            (make-outcome seed (append (if (and (eq? done 'caught-up) quiet) '() '(quiet)) (breaks s c)) stats '()))))
      (lambda () (close-doorway! s)))))

;; rule-5-run : -> Outcome
;; Rule 5 alone, with no device at random: A and B made, A linked to B, A
;; archived; the start cursor; the scan (A not listed); A unarchived; the
;; replay meets A first by its unarchive and must read its out-links.
(define (rule-5-run)
  (let* ((rng (make-rng 5))
         (stats (new-stats))
         (s (new-server "rule-5.db"))
         (a (fresh-id rng)) (b (fresh-id rng)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let* ((r (list (ask s device-auth 'PUT (node-path a) (doc "note" "a" "a" '() #f) (list (cons "If-None-Match" "*")))
                        (ask s device-auth 'PUT (node-path b) (doc "note" "b" "b" '() #f) (list (cons "If-None-Match" "*")))))
               (r (append r (list (ask s device-auth 'PUT (string-append (node-path a) "/links/mentions/" (id-text b))))))
               (r (append r (list (ask s device-auth 'POST (string-append (node-path a) "/archive") #f (match-h 1)))))
               (c (new-client s rng stats 5 7 0)))
          (start! c)
          (let ((r (append r (list (ask s device-auth 'POST (string-append (node-path a) "/unarchive") #f (match-h 2))))))
            (replay! c #f 50)
            (quiet! c #f)
            (make-outcome 0 (breaks s c) stats (map answer-status r)))))
      (lambda () (close-doorway! s)))))

;;; The runs, each under attempt

(define (seeds-from k n) (from-to k (+ k n -1)))

(define (run-all f seeds) (let loop ((ss seeds) (acc '())) (if (null? ss) (reverse acc) (loop (cdr ss) (cons (attempt (lambda () (f (car ss)))) acc)))))

(define (broken outs)
  (filter (lambda (x) x)
          (map (lambda (o) (cond ((not (outcome? o)) o) ((pair? (outcome-broke o)) (list (outcome-seed o) (outcome-broke o))) (else #f)))
               outs)))

(define (total outs name) (apply + (map (lambda (o) (if (outcome? o) (stat (outcome-stats o) name) 0)) outs)))

(define issue-plain (run-all (lambda (k) (sync-run k 'issue #f)) (seeds-from first-seed trials)))
(define issue-crash (run-all (lambda (k) (sync-run k 'issue #t)) (seeds-from (+ first-seed 1000) trials)))
(define zero-plain (run-all (lambda (k) (sync-run k 'zero #f)) (seeds-from (+ first-seed 2000) trials)))
(define zero-crash (run-all (lambda (k) (sync-run k 'zero #t)) (seeds-from (+ first-seed 3000) trials)))
(define restores (run-all restore-run (seeds-from first-seed (max 2 (div trials 2)))))
(define old-issue (run-all (lambda (k) (old-links-run k 'issue)) (seeds-from first-seed (max 1 (div trials 2)))))
(define old-zero (run-all (lambda (k) (old-links-run k 'zero)) (seeds-from first-seed (max 1 (div trials 2)))))
(define rule-5 (attempt rule-5-run))

(define all-runs (append issue-plain issue-crash zero-plain zero-crash restores old-issue old-zero))

;;; 1. The two clients, with crashes and without

(test-equal "issue's client (#21: start cursor, scan, replay, poll), no crash: every run's copy is the file's active nodes whole and its links"
  '() (broken issue-plain))

(test-equal "issue's client, a page in four crashed (part applied, checkpoint lost): every run converges"
  '() (broken issue-crash))

(test-equal "replay from no after (E2), no crash: every run converges"
  '() (broken zero-plain))

(test-equal "replay from no after, a page in four crashed: every run converges"
  '() (broken zero-crash))

;;; 2. A restore

(test-equal "restore: no -wal or -shm with the doorway closed; the client paged past the copy's newest seq; its next page after the copy is put back is 410; the copy kept the file's restore mark, the one the client's cursor held, so the 410 is the digest's"
  (map (lambda (o) #t) restores)
  (map (lambda (o) (and (outcome? o)
                        (let ((x (outcome-extra o)))
                          (and (not (memq 'wal-left (outcome-broke o))) (> (cadr x) (car x)) (eq? (caddr x) 'expired)
                               (eq? (cadddr x) #t)))))
       restores))

(test-equal "restore: after rule 7's rebuild and the poll, every run's copy is the restored file's"
  '() (broken restores))

;;; 2b. Slice 8's three windows (E5), closed by `techo restore`

(define window-seeds (seeds-from first-seed (max 2 (div trials 10))))
(define windows
  (map (lambda (w)
         (list w
               (map (lambda (k) (attempt (lambda () (window-run k w 'raw)))) window-seeds)
               (map (lambda (k) (attempt (lambda () (window-run k w 'command)))) window-seeds)))
       '(crashed bodies first-sync)))

(test-equal "E5's three windows, a backup taken after the saved cursor's page: put back by a raw copy, the client's next page is 200 (the window is open); by techo restore, 410, and after rule 7's rebuild the client converges"
  (map (lambda (w) (list w (map (lambda (k) 200) window-seeds) (map (lambda (k) (list 410 '())) window-seeds)))
       '(crashed bodies first-sync))
  (map (lambda (x) (list (car x) (map (lambda (r) (if (and (pair? r) (integer? (car r))) (car r) r)) (cadr x))
                         (caddr x)))
       windows))

;;; 3. Old link rows

(test-equal "old link rows (type and target NULL): the issue's client and the replay from no after read each source's links and converge"
  '() (broken (append old-issue old-zero)))

;;; 4. Rule 5 alone

(test-equal "rule 5: a node archived with a link before the scan, unarchived after, is met first by its unarchive; its out-links are read, and the copy converges"
  (list '(201 201 201 200 200) '() #t)
  (if (outcome? rule-5)
      (list (outcome-extra rule-5) (outcome-broke rule-5)
            (and (> (stat (outcome-stats rule-5) 'met-not-by-create) 0) (> (stat (outcome-stats rule-5) 'links-reads) 0)))
      rule-5))

;;; 5. What the runs met: no test above holds for want of the case

;; No false 410 (the build review): a client whose server was never
;; restored is never told its cursor expired.
(test-equal "no 410 without a restore: the two clients' runs, the old-link runs and rule 5's count none"
  '(0 0)
  (list (total (append issue-plain issue-crash zero-plain zero-crash old-issue old-zero) 'expired)
        (if (outcome? rule-5) (stat (outcome-stats rule-5) 'expired) rule-5)))

(test-equal "the runs met: crashes, 410s and rebuilds, null nodes, link items and old ones, nodes met first by another item, skips by rule 2, body fetches, links reads, every write of the device accepted somewhere, and no fault"
  '(#t #t #t #t #t #t #t #t #t #t #t 0)
  (list (> (total all-runs 'crashes) 20) (>= (total all-runs 'expired) (length restores))
        (>= (total all-runs 'rebuilds) (length restores))
        (> (total all-runs 'null-items) 20) (> (total all-runs 'link-items) 100) (> (total all-runs 'null-links) 10)
        (> (total all-runs 'met-not-by-create) 10) (> (total all-runs 'skipped) 50)
        (> (total all-runs 'body-fetches) 100) (> (total all-runs 'links-reads) 100)
        (for-all (lambda (op) (exists (lambda (code) (> (total all-runs (string->symbol (format "device-~a-~a" op code))) 0))
                                      '(200 201 204)))
                 '(create update restore task move bulk-move rename remove archive unarchive trash untrash purge link unlink))
        (+ (total all-runs 'device-fault) (total all-runs 'client-fault))))

(display (format "feed-sync: ~a runs of each client and crash setting, ~a restores, ~a old-link runs of each client; ~a client requests, ~a pages, ~a items, ~a crashes, ~a 410s and ~a rebuilds; ~a link items, ~a with link null; ~a null nodes; ~a nodes met first by another item than their create; ~a items skipped by rule 2; ~a body fetches, ~a links reads; in ~a ms\n"
                 trials (length restores) (length old-issue) (total all-runs 'client-requests) (total all-runs 'pages)
                 (total all-runs 'items) (total all-runs 'crashes) (total all-runs 'expired) (total all-runs 'rebuilds)
                 (total all-runs 'link-items) (total all-runs 'null-links) (total all-runs 'null-items)
                 (total all-runs 'met-not-by-create) (total all-runs 'skipped) (total all-runs 'body-fetches)
                 (total all-runs 'links-reads) (- (real-time) started)))

(test-end "feed-sync")

(exit (suite-exit-status runner))
