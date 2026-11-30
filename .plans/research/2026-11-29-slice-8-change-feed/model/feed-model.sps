#!r6rs
;; Spike 8, item 4: a model of the server (nodes with state, revision,
;; parent, content; links; a change log) and of issue 21's client protocol
;; (start cursor, paged scan of active nodes, target cursor, replay, poll),
;; with other devices' writes at random between every client request.
;; In memory, no I/O, seeded; nothing of Techo's code. Each feed SHAPE is a
;; server read and a client rule.
;;   feed-model.sps TRIALS SEED
(import (rnrs) (only (chezscheme) random random-seed format last-pair))

(define (show . xs) (for-each display xs) (newline))

;;; The server

;; Node: state (active archived trashed purged), rev, parent (id or #f), content (rev of last content write)
(define-record-type nd (fields (mutable state) (mutable rev) (mutable parent) (mutable content) (mutable body)))
;; content: the rev of the last change of title, body, props or tags; body: of the body alone
(define (make-nd* st rv par ct) (make-nd st rv par ct ct))
;; Row: seq node rev op target type
(define-record-type row (fields seq node rev op target type))
(define-record-type srv (fields nodes (mutable links) (mutable log) (mutable seq) (mutable ids)))
;; links: a hashtable (source type target) -> #t

(define (new-server) (make-srv (make-hashtable equal-hash equal?) (make-hashtable equal-hash equal?) '() 0 '()))
(define (node s id) (hashtable-ref (srv-nodes s) id #f))
(define (emit! s id op . tt)
  (srv-seq-set! s (+ 1 (srv-seq s)))
  (srv-log-set! s (cons (make-row (srv-seq s) id (nd-rev (node s id)) op
                                  (if (pair? tt) (car tt) #f) (if (pair? tt) (cadr tt) #f))
                        (srv-log s))))
(define (bump! s id) (let ((n (node s id))) (nd-rev-set! n (+ 1 (nd-rev n)))))
(define (live-ids s pred)
  (let-values (((ks vs) (hashtable-entries (srv-nodes s))))
    (let loop ((i 0) (acc '()))
      (if (= i (vector-length ks)) acc
          (loop (+ i 1) (if (pred (vector-ref vs i)) (cons (vector-ref ks i) acc) acc))))))
(define (pick l) (and (pair? l) (list-ref l (random (length l)))))
(define (state-is . ss) (lambda (n) (memq (nd-state n) ss)))

(define (fresh-id s)
  (let loop () (let ((id (random 1000000000))) (if (node s id) (loop) id))))

;; one random write by another device; answers its kind
(define (random-write! s)
  (let ((r (random 100)))
    (cond
     ((< r 14) (let ((id (fresh-id s)) (par (pick (live-ids s (state-is 'active)))))
                 (hashtable-set! (srv-nodes s) id (make-nd* 'active 1 (and (< (random 2) 1) par) 1))
                 (emit! s id 'create) 'create))
     ((< r 34) (let ((id (pick (live-ids s (state-is 'active 'archived)))))
                 (and id (begin (bump! s id) (nd-content-set! (node s id) (nd-rev (node s id)))
                                (nd-body-set! (node s id) (nd-rev (node s id)))
                                (emit! s id (pick '(update update update restore done))) 'update))))
     ((< r 40) (let ((id (pick (live-ids s (state-is 'active 'archived)))))
                 (and id (let ((par (pick (live-ids s (state-is 'active)))))
                           (bump! s id) (nd-parent-set! (node s id) (and (not (eqv? par id)) par))
                           (emit! s id 'move) 'move))))
     ((< r 43) ;; a bulk move: up to 8 children of one node, each a row
      (let ((p (pick (live-ids s (state-is 'active 'archived 'trashed)))))
        (and p (let ((kids (filter (lambda (k) (eqv? (nd-parent (node s k)) p))
                                   (live-ids s (state-is 'active 'archived)))))
                 (for-each (lambda (k) (bump! s k) (nd-parent-set! (node s k) #f) (emit! s k 'move))
                           (let take ((l kids) (n 8)) (if (or (null? l) (= n 0)) '() (cons (car l) (take (cdr l) (- n 1))))))
                 'bulk-move))))
     ((< r 47) ;; a tag rename step: up to 10 nodes in any live state, one transaction
      (let ((ids (live-ids s (state-is 'active 'archived 'trashed))))
        (for-each (lambda (k) (bump! s k) (nd-content-set! (node s k) (nd-rev (node s k))) (emit! s k 'tags))
                  (let take ((l ids) (n (random 10))) (if (or (null? l) (= n 0)) '() (cons (car l) (take (cdr l) (- n 1))))))
        'tags))
     ((< r 53) (state! s 'active 'archived 'archive))
     ((< r 58) (state! s 'archived 'active 'unarchive))
     ((< r 65) (state! s 'active 'trashed 'trash))
     ((< r 68) (state! s 'archived 'trashed 'trash))
     ((< r 74) (state! s 'trashed 'active 'untrash))
     ((< r 80) ;; purge: trashed, no children; drops every link both ways; one row
      (let ((id (pick (filter (lambda (k) (not (exists (lambda (j) (eqv? (nd-parent (node s j)) k))
                                                         (live-ids s (state-is 'active 'archived 'trashed)))))
                              (live-ids s (state-is 'trashed))))))
        (and id (let ((n (node s id)))
                  (bump! s id) (nd-state-set! n 'purged) (nd-parent-set! n #f)
                  (for-each (lambda (l) (when (or (eqv? (car l) id) (eqv? (caddr l) id)) (hashtable-delete! (srv-links s) l)))
                            (vector->list (hashtable-keys (srv-links s))))
                  (emit! s id 'purge) 'purge))))
     ((< r 92) ;; link: neither end trashed or purged; row on the source at its revision
      (let ((a (pick (live-ids s (state-is 'active 'archived)))) (b (pick (live-ids s (state-is 'active 'archived))))
            (ty (pick '(mentions related blocks))))
        (and a b (not (eqv? a b)) (not (hashtable-ref (srv-links s) (list a ty b) #f))
             (begin (hashtable-set! (srv-links s) (list a ty b) #t) (emit! s a 'link b ty) 'link))))
     (else ;; unlink: any state
      (let ((l (pick (vector->list (hashtable-keys (srv-links s))))))
        (and l (begin (hashtable-delete! (srv-links s) l) (emit! s (car l) 'unlink (caddr l) (cadr l)) 'unlink)))))))
(define (state! s from to op)
  (let ((id (pick (live-ids s (state-is from)))))
    (and id (begin (bump! s id) (nd-state-set! (node s id) to) (emit! s id op) op))))

;;; The server's reads (each one request)

(define (latest s) (srv-seq s))
(define (list-page s after n)
  (let* ((ids (list-sort < (live-ids s (state-is 'active))))
         (ids (filter (lambda (i) (> i after)) ids)))
    (let take ((l ids) (k n)) (if (or (null? l) (= k 0)) '() (cons (car l) (take (cdr l) (- k 1)))))))
(define (get-node s id)
  (let ((n (node s id)))
    (and n (not (eq? (nd-state n) 'purged)) (list (nd-state n) (nd-rev n) (nd-parent n) (nd-content n) (nd-body n)))))
;; a node's out-links, the other end in any live state (as GET .../links does)
(define (out-links s id)
  (filter (lambda (l) (eqv? (car l) id)) (vector->list (hashtable-keys (srv-links s)))))
(define (rows-after s c) (reverse (filter (lambda (r) (> (row-seq r) c)) (srv-log s))))
(define (take l n) (if (or (null? l) (= n 0)) '() (cons (car l) (take (cdr l) (- n 1)))))
;; Item: (seq node rev op target type now) ; now is (state parent rev) at read time, or #f
(define (now-of s id) (let ((n (node s id))) (list (nd-state n) (nd-parent n) (nd-rev n) (nd-content n) (nd-body n))))
(define (feed-page s shape c n)
  (case shape
    ((A A-target A-naive A-purge-out) (map (lambda (r) (item r #f)) (take (rows-after s c) n)))
    ((B B-head) (map (lambda (r) (item r (now-of s (row-node r)))) (take (rows-after s c) n)))
    ((D) (map (lambda (r) (item r (now-of s (row-node r))))
              (take (filter (lambda (r) (or (eq? (row-op r) 'purge) (eq? (nd-state (node s (row-node r))) 'active)))
                            (rows-after s c)) n)))
    ((C C-plain C-now)
     ;; each node once, at its newest row after c, in that row's order
     (let* ((rows (rows-after s c))
            (newest (make-hashtable equal-hash equal?)))
       (for-each (lambda (r) (hashtable-set! newest (row-node r) r)) rows)
       (map (lambda (r) (item r (and (eq? shape 'C-now) (now-of s (row-node r)))))
            (take (filter (lambda (r) (eq? r (hashtable-ref newest (row-node r) #f))) rows) n))))
    (else (assertion-violation 'feed-page "shape" shape))))
(define (item r now) (list (row-seq r) (row-node r) (row-rev r) (row-op r) (row-target r) (row-type r) now))

;;; The client

;; held: id -> (rev parent content) for active nodes it shows; known: id -> rev it has seen (any state)
;; graph: (source type target) -> #t, the out-links of the nodes it holds
(define-record-type cl (fields held known graph (mutable cursor) (mutable gets) (mutable link-gets)
                               (mutable pages) (mutable lists) (mutable wasted)))
(define (new-client) (make-cl (make-hashtable equal-hash equal?) (make-hashtable equal-hash equal?)
                              (make-hashtable equal-hash equal?) 0 0 0 0 0 0))
(define (known c id) (hashtable-ref (cl-known c) id 0))
(define (drop! c id)
  (hashtable-delete! (cl-held c) id)
  (for-each (lambda (l) (when (eqv? (car l) id) (hashtable-delete! (cl-graph c) l)))
            (vector->list (hashtable-keys (cl-graph c)))))
(define (drop-incident! c id)
  (for-each (lambda (l) (when (or (eqv? (car l) id) (eqv? (caddr l) id)) (hashtable-delete! (cl-graph c) l)))
            (vector->list (hashtable-keys (cl-graph c)))))
(define (refetch-links! c s id)
  (cl-link-gets-set! c (+ 1 (cl-link-gets c)))
  (for-each (lambda (l) (when (eqv? (car l) id) (hashtable-delete! (cl-graph c) l)))
            (vector->list (hashtable-keys (cl-graph c))))
  (for-each (lambda (l) (hashtable-set! (cl-graph c) l #t)) (out-links s id)))
;; fetch! : GET the node; hold it when active (and read its links when it was not held)
(define (fetch! c s id)
  (cl-gets-set! c (+ 1 (cl-gets c)))
  (let ((g (get-node s id)))
    (unless (and g (eq? (car g) 'active)) (cl-wasted-set! c (+ 1 (cl-wasted c))))
    (cond ((not g) (drop! c id) (drop-incident! c id) (hashtable-set! (cl-known c) id 1000000000))
          ((eq? (car g) 'active)
           (let ((was (hashtable-contains? (cl-held c) id)))
             (hashtable-set! (cl-held c) id (list (cadr g) (caddr g) (cadddr g) (list-ref g 4)))
             (hashtable-set! (cl-known c) id (cadr g))
             (unless was (refetch-links! c s id))))
          (else (drop! c id) (hashtable-set! (cl-known c) id (cadr g))))))

;; apply! : one feed item, by the shape's rule
(define (apply! c s shape it)
  (let ((id (list-ref it 1)) (rev (list-ref it 2)) (op (list-ref it 3)) (now (list-ref it 6)))
    (define (link-op!)
      (when (hashtable-contains? (cl-held c) id)
        (if (eq? shape 'A-target)
            (let ((l (list id (list-ref it 5) (list-ref it 4))))
              (if (eq? op 'link) (hashtable-set! (cl-graph c) l #t) (hashtable-delete! (cl-graph c) l)))
            (refetch-links! c s id))))
    (case shape
      ((A A-target A-purge-out)
       (cond ((eq? op 'purge) (drop! c id) (unless (eq? shape 'A-purge-out) (drop-incident! c id))
                              (hashtable-set! (cl-known c) id 1000000000))
             ((memq op '(link unlink)) (link-op!))
             ((<= rev (known c id)) #f)
             ((memq op '(archive trash)) (drop! c id) (hashtable-set! (cl-known c) id rev))
             (else (fetch! c s id))))
      ((A-naive) ;; skips every row at or below the revision it holds, a link's too
       (cond ((eq? op 'purge) (drop! c id) (drop-incident! c id) (hashtable-set! (cl-known c) id 1000000000))
             ((<= rev (known c id)) #f)
             ((memq op '(link unlink)) (link-op!) (hashtable-set! (cl-known c) id rev))
             ((memq op '(archive trash)) (drop! c id) (hashtable-set! (cl-known c) id rev))
             (else (fetch! c s id))))
      ((B D C-now)
       (let ((st (car now)) (par (cadr now)) (rnow (caddr now)))
         (cond ((or (eq? op 'purge) (eq? st 'purged)) (drop! c id) (drop-incident! c id)
                                                      (hashtable-set! (cl-known c) id 1000000000))
               ((and (memq op '(link unlink)) (not (eq? shape 'C-now))) (link-op!))
               ((and (eq? shape 'C-now) (<= rnow (known c id)))
                (when (memq op '(link unlink)) (link-op!)))
               ((<= rnow (known c id)) #f)
               ((not (eq? st 'active)) (drop! c id) (hashtable-set! (cl-known c) id rnow))
               ;; a move it can take without a fetch: it holds the revision before, and nothing came after.
               ;; Only with every row: coalesced, a link row can hide behind the move (C-now does not take it)
               ((and (not (eq? shape 'C-now)) (eq? op 'move) (= rev rnow) (= (known c id) (- rev 1))
                     (hashtable-contains? (cl-held c) id))
                (let ((h (hashtable-ref (cl-held c) id #f)))
                  (hashtable-set! (cl-held c) id (list rev par (caddr h) (cadddr h))) (hashtable-set! (cl-known c) id rev)))
               (else (fetch! c s id) (when (eq? shape 'C-now) (refetch-links! c s id))))))
      ((B-head) ;; the item carries the node's head as the list shows it: no GET unless its body changed
       (let ((st (car now)) (par (cadr now)) (rnow (caddr now)) (cnow (list-ref now 3)) (bnow (list-ref now 4))
             (h (hashtable-ref (cl-held c) id #f)))
         (cond ((or (eq? op 'purge) (eq? st 'purged)) (drop! c id) (drop-incident! c id)
                                                      (hashtable-set! (cl-known c) id 1000000000))
               ((memq op '(link unlink)) (link-op!))
               ((<= rnow (known c id)) #f)
               ((not (eq? st 'active)) (drop! c id) (hashtable-set! (cl-known c) id rnow))
               ((and h (= (cadddr h) bnow))
                (hashtable-set! (cl-held c) id (list rnow par cnow bnow)) (hashtable-set! (cl-known c) id rnow))
               (else (fetch! c s id)))))
      ((C C-plain)
       (cond ((eq? op 'purge) (drop! c id) (drop-incident! c id) (hashtable-set! (cl-known c) id 1000000000))
             ;; the newest row is an archive or a trash: that is the state now, no fetch
             ((and (memq op '(archive trash)) (> rev (known c id))) (drop! c id) (hashtable-set! (cl-known c) id rev))
             ((> rev (known c id)) (let ((was (hashtable-contains? (cl-held c) id)))
                                     (fetch! c s id)
                                     ;; a link change can hide behind a later row: read the links again
                                     (when (and (eq? shape 'C) was (hashtable-contains? (cl-held c) id))
                                       (refetch-links! c s id))))
             ((memq op '(link unlink)) (link-op!))
             (else #f)))
      (else (assertion-violation 'apply! "shape" shape)))))

;;; The checks

;; snapshot of the server: id -> (state rev)
(define (snap s)
  (let ((h (make-hashtable equal-hash equal?)))
    (let-values (((ks vs) (hashtable-entries (srv-nodes s))))
      (vector-for-each (lambda (k v) (hashtable-set! h k (list (nd-state v) (nd-rev v)))) ks vs))
    h))
;; covered? : the client knows each node at least as new as the snapshot T
(define (covered? c t)
  (let-values (((ks vs) (hashtable-entries t)))
    (let loop ((i 0))
      (or (= i (vector-length ks))
          (let* ((id (vector-ref ks i)) (st (car (vector-ref vs i))) (rv (cadr (vector-ref vs i)))
                 (held (hashtable-contains? (cl-held c) id)) (kn (known c id)))
            (and (if (eq? st 'active)
                     (>= kn rv)                       ; seen at rev or after
                     (or (not held) (> kn rv)))       ; not shown, unless seen back after
                 (loop (+ i 1))))))))
;; converged? : the client's copy is the server's active set, and its graph the out-links of that set
(define (converged? c s)
  (let ((act (live-ids s (state-is 'active))))
    (and (= (length act) (vector-length (hashtable-keys (cl-held c))))
         (for-all (lambda (id)
                    (let ((h (hashtable-ref (cl-held c) id #f)) (n (node s id)))
                      (and h (= (car h) (nd-rev n)) (eqv? (cadr h) (nd-parent n)) (= (caddr h) (nd-content n)))))
                  act))))
(define (graph-ok? c s)
  (let ((want (filter (lambda (l) (eq? (nd-state (node s (car l))) 'active)) (vector->list (hashtable-keys (srv-links s)))))
        (have (vector->list (hashtable-keys (cl-graph c)))))
    (and (= (length want) (length have)) (for-all (lambda (l) (hashtable-ref (cl-graph c) l #f)) want))))

;;; One run of the protocol

;; Run: (covered-at-target converged graph-ok gets link-gets pages lists ac1 ac2 crashes)
(define list-limit 20)
(define feed-limit 10)
(define (writes! s k) (do ((i 0 (+ i 1))) ((= i k)) (random-write! s)))
(define (run shape init churn crash?)
  (let ((s (new-server)) (c (new-client)) (ac1 0) (ac2 0) (crashes 0) (scan-gets 0) (scan-link-gets 0))
    (writes! s init)
    ;; 1. the start cursor, persisted
    (let ((c0 (latest s)))
      (cl-cursor-set! c c0)
      ;; 2. the scan: pages of active nodes by id; each listed node's body fetched after its page
      (let scan ((after -1))
        (writes! s (random (+ churn 1)))
        (cl-lists-set! c (+ 1 (cl-lists c)))
        (let ((page (list-page s after list-limit)))
          (unless (null? page)
            (for-each (lambda (id)
                        (writes! s (random (+ churn 1)))
                        (let ((before (node s id)))
                          (when (eq? (nd-state before) 'purged) (set! ac2 (+ ac2 1))))
                        (fetch! c s id))
                      page)
            ;; acceptance case 1 is in play when, by now, a node behind this page was made or reactivated
            (let ((last (car (last-pair page))))
              (writes! s (random (+ churn 1)))
              (scan last)))))
      (set! scan-gets (cl-gets c)) (set! scan-link-gets (cl-link-gets c))
      (cl-gets-set! c 0) (cl-link-gets-set! c 0) (cl-wasted-set! c 0)
      ;; count: a node now active, behind the scan's end, that the scan never held
      (set! ac1 (length (filter (lambda (id) (not (hashtable-contains? (cl-held c) id))) (live-ids s (state-is 'active)))))
      ;; 3. the target
      (let* ((t (latest s)) (tsnap (snap s)) (covered #f))
        ;; 4. replay from the start cursor, then 5. poll until a page is empty with no more writes
        (let replay ((cursor c0) (quiet 0) (steps 0))
          (writes! s (if (> steps 60) 0 (random (+ churn 1))))
          (cl-pages-set! c (+ 1 (cl-pages c)))
          (let ((page (feed-page s shape cursor feed-limit)))
            (if (null? page)
                (if (or (< steps 60) (< quiet 1)) (replay cursor (+ quiet 1) (+ steps 1)) #f)
                (let ((crash (and crash? (= 0 (random 6)))))
                  ;; a crash: part of the page applied, the checkpoint not written
                  (for-each (lambda (it) (apply! c s shape it))
                            (if crash (take page (random (length page))) page))
                  (if crash
                      (begin (set! crashes (+ crashes 1)) (replay cursor 0 (+ steps 1)))
                      (let ((next (car (car (last-pair page)))))
                        (when (and (not covered) (>= next t)) (set! covered (if (covered? c tsnap) 'yes 'no)))
                        (replay next 0 (+ steps 1))))))))
        (list (or covered (if (covered? c tsnap) 'yes 'no)) (converged? c s) (graph-ok? c s)
              (cl-gets c) (cl-link-gets c) (cl-pages c) (cl-lists c) ac1 ac2 crashes
              scan-gets scan-link-gets (cl-wasted c) (length (live-ids s (state-is 'active))) (srv-seq s))))))

;;; The fixed cases of the issue

(define (case-empty shape)
  ;; an empty account gets a cursor (0) and later sees its first create
  (let ((s (new-server)) (c (new-client)))
    (let ((c0 (latest s)))
      (hashtable-set! (srv-nodes s) 42 (make-nd* 'active 1 #f 1)) (emit! s 42 'create)
      (for-each (lambda (it) (apply! c s shape it)) (feed-page s shape c0 feed-limit))
      (list c0 (hashtable-contains? (cl-held c) 42)))))
(define (case-behind shape)
  ;; the scan has read the page holding ids 10 and 20; then 5 is made, 10 untrashed, 15 unarchived
  (let ((s (new-server)) (c (new-client)))
    (for-each (lambda (id st) (hashtable-set! (srv-nodes s) id (make-nd* st 1 #f 1)) (emit! s id 'create))
              '(10 15 20 30) '(active active active active))
    (bump! s 10) (nd-state-set! (node s 10) 'trashed) (emit! s 10 'trash)
    (bump! s 15) (nd-state-set! (node s 15) 'archived) (emit! s 15 'archive)
    (let ((c0 (latest s)))
      (for-each (lambda (id) (fetch! c s id)) (list-page s -1 2))      ; 20 and 30
      (hashtable-set! (srv-nodes s) 5 (make-nd* 'active 1 #f 1)) (emit! s 5 'create)
      (bump! s 10) (nd-state-set! (node s 10) 'active) (emit! s 10 'untrash)
      (bump! s 15) (nd-state-set! (node s 15) 'active) (emit! s 15 'unarchive)
      (let loop ((cur c0))
        (let ((page (feed-page s shape cur feed-limit)))
          (unless (null? page) (for-each (lambda (it) (apply! c s shape it)) page) (loop (car (car (last-pair page)))))))
      (map (lambda (id) (hashtable-contains? (cl-held c) id)) '(5 10 15 20 30)))))
(define (case-purged shape)
  ;; listed, then purged before its body is fetched: a purge event, and gone
  (let ((s (new-server)) (c (new-client)))
    (hashtable-set! (srv-nodes s) 7 (make-nd* 'active 1 #f 1)) (emit! s 7 'create)
    (hashtable-set! (srv-nodes s) 8 (make-nd* 'active 1 #f 1)) (emit! s 8 'create)
    (hashtable-set! (srv-links s) (list 8 'mentions 7) #t) (emit! s 8 'link 7 'mentions)
    (let* ((c0 (latest s)) (listed (list-page s -1 10)))
      (fetch! c s 8)
      (bump! s 7) (nd-state-set! (node s 7) 'trashed) (emit! s 7 'trash)
      (bump! s 7) (nd-state-set! (node s 7) 'purged) (hashtable-delete! (srv-links s) (list 8 'mentions 7)) (emit! s 7 'purge)
      (let ((got (get-node s 7)))
        (fetch! c s 7)
        (let ((page (feed-page s shape c0 feed-limit)))
          (for-each (lambda (it) (apply! c s shape it)) page)
          (list listed got (map (lambda (it) (list-ref it 3)) (filter (lambda (it) (eqv? (list-ref it 1) 7)) page))
                (hashtable-contains? (cl-held c) 7) (graph-ok? c s)))))))

;; the smallest failure of a coalesced feed's "covered": X changed at seq 2, Y at 3, Z at 4; the
;; target is 4; X changes again at 5; pages of 2 from the start cursor 1
(define (case-cover shape)
  (let ((s (new-server)) (c (new-client)))
    (hashtable-set! (srv-nodes s) 1 (make-nd* 'active 1 #f 1)) (emit! s 1 'create)          ; seq 1: X made
    (let ((c0 (latest s)))
      (bump! s 1) (nd-content-set! (node s 1) 2) (nd-body-set! (node s 1) 2) (emit! s 1 (quote update))                        ; seq 2: X rev 2
      (hashtable-set! (srv-nodes s) 2 (make-nd* 'active 1 #f 1)) (emit! s 2 'create)         ; seq 3: Y
      (hashtable-set! (srv-nodes s) 3 (make-nd* 'active 1 #f 1)) (emit! s 3 'create)         ; seq 4: Z
      (let ((t (latest s)) (tsnap (snap s)))
        (bump! s 1) (nd-content-set! (node s 1) 3) (nd-body-set! (node s 1) 3) (emit! s 1 (quote update))                      ; seq 5: X rev 3
        (let loop ((cur c0) (pages 0))
          (let ((page (feed-page-n s shape cur 2)))
            (for-each (lambda (it) (apply! c s shape it)) page)
            (let ((next (car (car (last-pair page)))))
              (if (>= next t)
                  (list 'target t 'pages (+ pages 1) 'cursor next 'covered (covered? c tsnap)
                        'X-held-at (let ((h (hashtable-ref (cl-held c) 1 #f))) (and h (car h))))
                  (loop next (+ pages 1))))))))))
(define (feed-page-n s shape c n)
  (let ((keep feed-limit)) (set! feed-limit n) (let ((p (feed-page s shape c n))) (set! feed-limit keep) p)))

;;; Main

(define args (cdr (command-line)))
(define trials (string->number (car args)))
(random-seed (string->number (cadr args)))
(define shapes '(A A-target A-naive A-purge-out B B-head C C-plain C-now D))
(define init-writes 400)
(show "fixed cases (each shape):")
(for-each (lambda (sh)
            (show "  " sh ": empty account " (case-empty sh) "; behind the scan (5 10 15 20 30 held?) " (case-behind sh)
                  "; listed then purged " (case-purged sh))
            (show "      covered at the target, pages of 2: " (case-cover sh)))
          shapes)
(show "random runs: " trials " a shape and setting; " init-writes " writes before the start cursor, list page " list-limit ", feed page " feed-limit)
(for-each
 (lambda (setting)
   (let ((churn (car setting)) (crash? (cadr setting)))
     (show "churn " churn " writes between requests (0 to " churn "), crashes " crash?)
     (show "  shape        covered  converged graph-ok | replay: GETs  wasted link-GETs pages | scan: GETs link-GETs | ac1  ac2  crash | active rows")
     (for-each
      (lambda (sh)
        (let loop ((i 0) (cov 0) (conv 0) (gr 0) (gets 0) (lg 0) (pg 0) (a1 0) (a2 0) (cr 0) (sg 0) (slg 0) (w 0) (act 0) (rows 0))
          (define (avg x) (/ x 1.0 trials))
          (if (= i trials)
              (show (format "  ~12a ~7d ~9d ~8d |      ~7,1f ~6,1f ~8,1f ~6,1f | ~9,1f ~9,1f | ~4d ~4d ~5d | ~6,1f ~6,1f"
                            sh cov conv gr (avg gets) (avg w) (avg lg) (avg pg) (avg sg) (avg slg) a1 a2 cr (avg act) (avg rows)))
              (let ((r (run sh init-writes churn crash?)))
                (loop (+ i 1) (if (eq? (car r) 'yes) (+ cov 1) cov) (if (cadr r) (+ conv 1) conv)
                      (if (caddr r) (+ gr 1) gr) (+ gets (list-ref r 3)) (+ lg (list-ref r 4)) (+ pg (list-ref r 5))
                      (if (> (list-ref r 7) 0) (+ a1 1) a1) (if (> (list-ref r 8) 0) (+ a2 1) a2)
                      (if (> (list-ref r 9) 0) (+ cr 1) cr) (+ sg (list-ref r 10)) (+ slg (list-ref r 11))
                      (+ w (list-ref r 12)) (+ act (list-ref r 13)) (+ rows (list-ref r 14)))))))
      shapes)))
 '((0 #f) (1 #f) (3 #f) (8 #f) (3 #t)))
