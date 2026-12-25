#!r6rs
;;; The restore mark's suite: slice 11's layer 1, its plan's "The model".
;;; (request-model) is explored with one restore: the server holds the
;;; file's mark, a restore gives it one it never had, every answer made in a
;;; job carries it, and a write may send one; the client is (request-client)'s
;;; reference client with M1 to M5 and N10. Pure: no file, no SQLite.
;;; Split from tests/test-request-model.sps, which keeps slice 10's runs,
;;; for time; tests/test-request-backup.sps holds the right runs with a
;;; backup taken at any step. It runs:
;;;
;;;   clauses    the restore, the marked answers, the server's order and the
;;;              client's sync, the lookup after it (N10), M4 and M5, the
;;;              (backup) step, step by step
;;;   the hole   its nine steps refused; today's build writes them blind
;;;   S2, S4     as they are, both break at the restore itself (so S2m, S4m)
;;;   wrong      the wrong servers (mark-ignored, mark-after, mark-first,
;;;              mark-late) and clients (any-mark, the plan's first rules;
;;;              landed-any-mark and kept-any-mark, M5 but for a landing or
;;;              a kept answer; one-mark; no-reread; no-sync-lookup, the
;;;              sync before N10, with a backup at any step (B1);
;;;              revision-content, on a move with a third parent (B2);
;;;              no-state, on a node trashed or archived (states)), and
;;;              the no-mark limit: each its shortest violation; N10's
;;;              finality attacked (a copy with no mark, an old copy in
;;;              flight, two restores, a restore that keeps a mark)
;;;   right      the right server and client hold every property, scenario
;;;              by scenario, the run's start restored; the suite prints the
;;;              worlds
;;;   export     the restore runs' files
;;;
;;; The properties are (request-model)'s, a run with a restore asking S1,
;;; S2m, S3, S4m, S5, S6, S6k, R1, R2 and the final check.
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (techo-testing)
        (explore)
        (request-client)
        (request-model)
        (only (request-traces) restore-traces restore-depth-runs mark-files export-names export-file trace-steps
              steps->labels named-name named-kind named-scenario named-settings named-expect named-trace named-config)
        (only (jsonparse easy) json->string string->json)
        (only (chezscheme) real-time))

(define runner (test-runner-simple))
(test-runner-current runner)

;; A failing test shows what it expected and what it saw.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (memq (test-result-kind r) '(fail xpass))
        (let ((out (current-output-port)))
          (put-string out "  expected: ") (write (test-result-ref r 'expected-value) out) (newline out)
          (put-string out "  actual:   ") (write (test-result-ref r 'actual-value) out) (newline out)
          (flush-output-port out))))))

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

(define (s+ . xs) (apply string-append xs))

(define started (real-time))

;; The worlds the explorations that held explored, for the report.
(define worlds (make-eq-hashtable))
(define (count! n) (hashtable-update! worlds 'total (lambda (k) (+ k n)) 0))

;; split : String String -> (Listof String)
(define (split s sep)
  (let ((n (string-length s)) (k (string-length sep)))
    (let loop ((i 0) (from 0) (acc '()))
      (cond ((> (+ i k) n) (reverse (cons (substring s from n) acc)))
            ((string=? (substring s i (+ i k)) sep)
             (loop (+ i k) (+ i k) (cons (substring s from i) acc)))
            (else (loop (+ i 1) from acc))))))

;; property-of : String -> Symbol     "S2: ..." -> S2
(define (property-of seg)
  (let loop ((i 0))
    (cond ((= i (string-length seg)) (string->symbol seg))
          ((char=? (string-ref seg i) #\:) (string->symbol (substring seg 0 i)))
          (else (loop (+ i 1))))))

(define (properties-of msg) (map property-of (split msg " | ")))

;; verdict : Result -> Any
;; (ok) for a world space that holds, counted; (violated props trace) for
;; a violation, the properties it names; anything else as it is.
(define (verdict r)
  (cond ((and (pair? r) (eq? (car r) 'ok)) (count! (cadr r)) '(ok))
        ((and (pair? r) (eq? (car r) 'violated)) (list 'violated (properties-of (cadr r)) (caddr r)))
        (else r)))

;; explored : Scenario Settings -> Any
(define (explored sc settings)
  (attempt (lambda () (verdict (model-explore (model-config sc settings))))))

;; replayed : Config (Listof Label) -> Any
;; The properties broken at the world TRACE leads to from the start: the
;; invariant's, and final when no step is left there and the final check
;; fails; or where the replay found no such step.
(define (replayed c trace)
  (attempt
   (lambda ()
     (let ((r (model-replay c trace)))
       (if (eq? (car r) 'world)
           (let* ((w (cadr r)) (inv (model-invariant c w))
                  (fin (and (null? (model-next c w)) (model-final c w))))
             (append (if inv (properties-of inv) '()) (if fin (properties-of fin) '())))
           r)))))

;; end-world : Config (Listof Label) -> World
(define (end-world c trace)
  (let ((r (model-replay c trace))) (if (eq? (car r) 'world) (cadr r) (raise r))))

(define (request w id) (let ((e (client-entry (world-client w) id))) (and e (entry-request e))))

(define (belief-of c w id)
  (let ((e (client-entry (world-client w) id)))
    (client-belief (config-ref c 'flags) (world-client w) e)))

(test-begin "request-mark")

;;; The restore mark (slice 11). The server holds a mark, and a restore gives
;;; it one it never had; every answer made in a job carries it, read with
;;; its data; a write may send one, and is refused restored, nothing
;;; written, when it is not the file's: after the request ID (a replay
;;; wins), before the node. The client keeps a mark a revision and syncs on
;;; another ((request-client)'s M1 to M4), and an answer settles a request
;;; only when it carries the mark the request is now sent with (M5, the
;;; owner's N9). A run with a restore asks S2m and S4m, S2 and S4 across a
;;; restore (as they are, both break at the restore itself, before any
;;; answer can tell the client: held below), S6 and S6k (a landed or a
;;; kept belief is kept) and R2, the order's own.
;;;
;;; This model found the plan's first rules wrong: an old copy's echoed
;;; 412, made in the file a restore replaced, was taken as final for a
;;; request the sync had sent again with the new mark, and that copy lands
;;; (S2m), or its merge carries an intent the node holds (S3). The owner
;;; took M5, for every answer (N9). The first rules are now a wrong client
;;; (any-mark), and so are M5 for refusals and kept answers alone
;;; (landed-any-mark), which only S6 catches, and M5 but for a link's kept
;;; answer (kept-any-mark), which only S6k catches.

(define restore-props '(S1 S2m S3 S4m S5 S6 S6k R1 R2))

;; marked-settings : Settings -> Settings
;; One restore and the restore properties, under MORE: a setting there
;; wins.
(define (marked-settings more)
  (append more (list '(restores . 1) (cons 'properties restore-props))))

(define mark-cfg (model-config scenario-replace (marked-settings '())))
(define (mark-cfg-with more) (model-config scenario-replace (marked-settings more)))
(define (wire-answer w id) (find (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) id))) (world-wire w)))

;; with-ask : Trace Symbol -> Trace
;; TRACE with ID's lookup, answered unknown_request with m1, after its first
;; (sync): the step N10 puts between the sync and the request's next copy.
;; A trace of a client built on no-sync-lookup (any-mark, landed-any-mark,
;; kept-any-mark) has none, and the right client follows it so.
(define (with-ask trace id)
  (let loop ((t trace) (acc '()))
    (cond ((null? t) (reverse acc))
          ((equal? (car t) '(sync)) (append (reverse (cons '(sync) acc)) (cons (list 'ask id '(unknown unknown_request m1)) (cdr t))))
          (else (loop (cdr t) (cons (car t) acc))))))

;; The hole, as the plan reproduced it on today's build: x2 merged from the
;; head at revision 2 before the restore, sent after it to a node at
;; revision 2 again, with another peer's text
(define hole '((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
               (restore) (peer write A) (send x2) (arrive x2)))

(test-equal "clause, slice 11: the file starts with m0; a restore puts the start back with m1, a mark it never had, the wire and the client kept"
  '(m0 m1 #t #t ((answer x1 (applied 2 #t) 3)) #t)
  (attempt (lambda ()
             (let ((w0 (model-start mark-cfg))
                   (w1 (end-world mark-cfg '((send x1) (arrive x1))))
                   (w2 (end-world mark-cfg '((send x1) (arrive x1) (restore)))))
               (list (server-mark (world-server w0)) (server-mark (world-server w2))
                     (equal? (server-nodes (world-server w2)) (server-nodes (world-server w0)))
                     (equal? (server-changes (world-server w2)) (server-changes (world-server w0)))
                     (world-wire w2)
                     (equal? (world-client w1) (world-client w2)))))))

(test-equal "clause: after a restore a copy with the old mark is refused restored, with the echo and the file's mark, nothing written and no ID kept; a copy with no mark (no-mark) is judged as before, and applies"
  '(((answer x1 (refused restored #t m1) 1002)) 2 #f ((answer x1 (applied 2 #t m1) 1003 none)))
  (attempt (lambda ()
             (let ((w (end-world mark-cfg '((restore) (send x1) (arrive x1))))
                   (wn (end-world (mark-cfg-with '((flags . (no-mark)))) '((restore) (send x1) (arrive x1 none)))))
               (list (world-wire w) (length (server-changes (world-server w)))
                     (exists (lambda (r) (list-ref r 6)) (server-changes (world-server w)))
                     (world-wire wn))))))

(define replay-trace
  '((send x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
    (ask x1 (unknown unknown_request m1)) (send x1) (arrive x1 m1) (arrive x1)))

(test-equal "clause: a replay wins over a wrong mark (N5, R2): x1 landed in m1 by its copy with m1, and its copy with m0, sent before the restore, is replayed; mark-first refuses it restored"
  '((answer x1 (replay 2 #t m1) 1003) (answer x1 (refused restored #t m1) 1003))
  (attempt (lambda ()
             (map (lambda (cfg)
                    (find (lambda (i) (and (eq? (car i) 'answer) (memq (car (caddr i)) '(replay refused))))
                          (world-wire (end-world cfg replay-trace))))
                  (list mark-cfg (mark-cfg-with '((server . mark-first))))))))

(test-equal "clause: mark-after writes x1 and stamps it, then answers restored"
  '(((answer x1 (refused restored #t m1) 1003)) (3 A "update" 2 #f #f x1 x1 #f))
  (attempt (lambda ()
             (let ((w (end-world (mark-cfg-with '((server . mark-after))) '((restore) (send x1) (arrive x1)))))
               (list (world-wire w) (car (server-changes (world-server w))))))))

(test-equal "clause: an answer made before a restore and delivered after it carries the mark it was made with; mark-late's carries the file's as it is delivered"
  '(((deliver x1 (applied 2 #t))) ((deliver x1 (applied 2 #t m1))))
  (attempt (lambda ()
             (map (lambda (cfg) (filter (lambda (l) (eq? (car l) 'deliver))
                                        (map car (model-next cfg (end-world cfg '((send x1) (arrive x1) (restore)))))))
                  (list mark-cfg (mark-cfg-with '((server . mark-late))))))))

(define restored-trace '((restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1))))

(test-equal "clause: an answer whose mark is not the synced one makes a sync due (M3); the sync reads A with m1 and holds x1 back, judged under m1 (N10): not sent, asked; the lookup's unknown_request with m1, A read as x1's base, sends x1 again unchanged with m1, at once: for the send bound a copy with a new mark is another message"
  '((m0 m1 #t) (m1 #f m1 (check m1) m1 (x1) ()) (m1 ((copy x1 m1))))
  (attempt (lambda ()
             (let* ((c1 (world-client (end-world mark-cfg restored-trace)))
                    (c2 (world-client (end-world mark-cfg (append restored-trace '((sync))))))
                    (asked (append restored-trace '((sync) (ask x1 (unknown unknown_request m1))))))
               (list (list (client-synced c1) (client-doubt c1) (client-may-sync? '() c1))
                     (list (client-synced c2) (client-doubt c2) (client-view-mark c2 'A)
                           (entry-mark (client-entry c2 'x1)) (client-copy-mark '() c2 'x1)
                           (client-may-ask '() c2) (client-would-send '() c2))
                     (list (entry-mark (client-entry (world-client (end-world mark-cfg asked)) 'x1))
                           (world-wire (end-world mark-cfg (append asked '((send x1)))))))))))

(define lost-trace '((restore) (peer write A) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
                     (ask x1 (unknown unknown_request m1))))

(test-equal "clause: the sync, then the lookup's unknown_request (N10): a base the read shows changed is lost to the restore, never, and merged as after a 412, the new request at the head with m1"
  '(lost never (x1) (2 (2 (a0 p1) active #f) (x1) m1))
  (attempt (lambda ()
             (let* ((w (end-world mark-cfg lost-trace)) (c (world-client w))
                    (w2 (end-world mark-cfg (append lost-trace '((merge x1 x2)))))
                    (r (request w2 'x2)))
               (list (entry-mark (client-entry c 'x1)) (belief-of mark-cfg w 'x1) (client-mergeable '() c)
                     (list (request-pre r) (request-assumed r) (request-carries r)
                           (entry-mark (client-entry (world-client w2) 'x2))))))))

(test-equal "clause: a request given up while sent with another mark is held back by the sync too, and lost, never, at the lookup's unknown_request with m1 (N10): no copy of it carries the file's mark; its successor, its base read again, is sent with m1"
  '(lost never m1)
  (attempt (lambda ()
             (let* ((cfg (mark-cfg-with '((flags . (give-up)) (copies . 1))))
                    (w (end-world cfg '((send x1) (give-up x1 x2) (restore) (send x2) (arrive x2)
                                        (deliver x2 (refused restored #t m1)) (sync)
                                        (ask x1 (unknown unknown_request m1)) (ask x2 (unknown unknown_request m1))))))
               (list (entry-mark (client-entry (world-client w) 'x1)) (belief-of cfg w 'x1)
                     (entry-mark (client-entry (world-client w) 'x2)))))))

(test-equal "clause: a create and a link send the synced mark; after the sync and the lookup's unknown_request (N10) a create whose read shows no node, and a link, are sent again with m1; a create whose read shows the node, made by the peer since the restore, is lost and merged into it (G4)"
  '((m0 m1) (m0 m1) (lost (x1)))
  (attempt (lambda ()
             (let* ((cp (model-config scenario-create-purged (marked-settings '())))
                    (lk (model-config scenario-link (marked-settings '())))
                    (t (lambda (before) (append '((restore)) before
                                                '((send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
                                                  (ask x1 (unknown unknown_request m1))))))
                    (mark-of (lambda (cfg trace) (entry-mark (client-entry (world-client (end-world cfg trace)) 'x1)))))
               (list (list (mark-of cp '()) (mark-of cp (t '())))
                     (list (mark-of lk '()) (mark-of lk (t '())))
                     (let ((c (world-client (end-world cp (t '((peer create A #f)))))))
                       (list (entry-mark (client-entry c 'x1)) (client-mergeable '() c))))))))

(test-equal "clause: M4: a lookup's answer whose mark is not the mark of the node's read is no proof: it is not written down, and a sync is due"
  '((ask x1 (unknown unknown_request m1)) () m1)
  (attempt (lambda ()
             (let* ((cfg (mark-cfg-with '((flags . (give-up)) (copies . 1))))
                    (w (end-world cfg '((send x1) (give-up x1) (restore))))
                    (step (find (lambda (p) (eq? (caar p) 'ask)) (model-next cfg w))))
               (list (car step) (entry-answers (client-entry (world-client (cdr step)) 'x1))
                     (client-doubt (world-client (cdr step))))))))

(test-equal "clause: the final check, asked of a world, names a request whose every copy the file refuses as restored; after the sync, its copy with m1 would apply"
  '("final: x1 is unresolved, and every copy it sends now is refused restored"
    "final: x1 is unresolved, and would apply now")
  (attempt (lambda ()
             (map (lambda (trace) (model-final mark-cfg (end-world mark-cfg trace)))
                  (list restored-trace (append restored-trace '((sync))))))))

(define any-mark-cfg
  (model-config scenario-replace '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2)) (flags . (any-mark)))))

(test-equal "clause: M5 (N9), a refusal: an echoed 412 that carries the mark x1 is sent with is final; once the sync sends x1 again with m1, the 412 from m0 settles nothing; the plan's first rules (any-mark) take it final still"
  '(never unknown never)
  (attempt (lambda ()
             (let ((t '((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
                        (deliver x1 (refused restored #t m1)) (sync) (deliver x1 (refused precondition_failed #t)))))
               (list (belief-of mark-cfg (end-world mark-cfg '((peer write A) (send x1) (arrive x1)
                                                               (deliver x1 (refused precondition_failed #t))))
                                'x1)
                     (belief-of mark-cfg (end-world mark-cfg t) 'x1)
                     (belief-of any-mark-cfg (end-world any-mark-cfg t) 'x1))))))

(define stale-landing
  '((send x1) (send x1) (arrive x1) (restore) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
    (deliver x1 (applied 2 #t))))

(test-equal "clause: M5 (N9), a landing: x1's applied answer from m0, delivered after the sync sent x1 again with m1, settles nothing: x1 stays unknown, A's view stays at revision 1 with m1 (M1); x1's copy with m1 lands, and settles it; landed-any-mark takes the old answer for landed"
  '(unknown (A 1 (a0) active #t #f) m1 (landed 2) (landed 2))
  (attempt (lambda ()
             (let* ((cfg (model-config scenario-replace-twice (marked-settings '())))
                    (landed (model-config scenario-replace-twice (marked-settings '((flags . (landed-any-mark))))))
                    (w (end-world cfg stale-landing)))
               (list (belief-of cfg w 'x1) (client-view (world-client w) 'A) (client-view-mark (world-client w) 'A)
                     (belief-of cfg (end-world cfg (append stale-landing '((ask x1 (unknown unknown_request m1))
                                                                           (send x1) (arrive x1 m1)
                                                                           (deliver x1 (applied 2 #t m1)))))
                                'x1)
                     (belief-of landed (end-world landed stale-landing) 'x1))))))

(define kept-trace
  '((peer link A "related" P) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
    (deliver x1 (refused restored #t m1)) (sync) (send x1) (deliver x1 (kept #f #t)) (drop x1 m1)))

(test-equal "clause: M5 (N9), a kept answer: x1's link PUT answered kept by m0 (the peer had made the link there), delivered after the sync sent x1 again with m1, settles nothing, and x1 is sent again; an unlink's echoed 404 from m0, after a sync to m1, settles nothing, one with m1 settles it kept; kept-any-mark takes both old ones kept"
  '((unknown #t) kept (unknown kept) kept)
  (attempt (lambda ()
             (let* ((cfg (model-config scenario-link (marked-settings '())))
                    (wrong (model-config scenario-link (marked-settings '((flags . (kept-any-mark))))))
                    (t (reverse (cdr (reverse kept-trace))))
                    (w (end-world cfg (with-ask t 'x1)))
                    (unlink (lambda (flags)
                              (client-sync flags (client-start (client-views (world-client (model-start cfg)))
                                                               '((unlink A "related" P)) 'x1)
                                           (list (cons 'A '(1 (a0) active #f))) 'm1)))
                    (belief (lambda (flags c a) (let ((c2 (client-receive flags c 'x1 a)))
                                                  (client-belief flags c2 (client-entry c2 'x1))))))
               (list (list (belief-of cfg w 'x1) (and (assoc '(send x1) (model-next cfg w)) #t))
                     (belief-of wrong (end-world wrong t) 'x1)
                     (list (belief '() (unlink '()) '(refused not_found #t))
                           (belief '() (unlink '()) '(refused not_found #t m1)))
                     (belief '(kept-any-mark) (unlink '(kept-any-mark)) '(refused not_found #t)))))))

(test-equal "slice 11: the hole's nine steps on the right server: x2, sent with the mark its base came with, is refused restored, and nothing breaks; today's build (mark-ignored) writes it blind (S3)"
  '((() (answer x2 (refused restored #t m1) 1003)) (S3))
  (attempt (lambda ()
             (let ((plain (model-config scenario-replace '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2)))))
                   (today (model-config scenario-replace '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2))
                                                           (server . mark-ignored)))))
               (list (list (replayed plain hole) (wire-answer (end-world plain hole) 'x2))
                     (replayed today hole))))))

(test-equal "slice 11: S2 and S4 as they are break at the first restore after a landing, before any answer can tell the client: why a restore run asks S2m and S4m"
  '(violated (S2 S4) ((send x1) (arrive x1) (deliver x1 (applied 1 #t)) (restore)))
  (explored scenario-create (marked-settings '((properties . (S1 S2 S3 S4 S5 R1))))))

(define any-mark-settings '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2)) (flags . (any-mark))))
(define any-mark-trace
  '((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
    (deliver x1 (refused restored #t m1)) (sync) (send x1) (arrive x1 m1)
    (deliver x1 (refused precondition_failed #t))))

(test-equal "slice 11, a wrong client, the plan's first rules (any-mark), two copies: x1's old copy's 412, made in m0, is taken final after the sync sent x1 again with m1, and that copy lands (S2m)"
  (list 'violated '(S2m) any-mark-trace)
  (explored scenario-replace any-mark-settings))

(test-equal "slice 11, a wrong client, the plan's first rules (any-mark), S3 alone: x1's merge, from that 412, carries x1 onto a node that holds it"
  '(violated (S3) ((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
                   (deliver x1 (refused restored #t m1)) (sync) (send x1) (arrive x1 m1)
                   (deliver x1 (refused precondition_failed #t)) (merge x1 x2) (send x2) (arrive x2 m1)))
  (explored scenario-replace '((restores . 1) (properties . (S3)) (final . #f) (flags . (any-mark)))))

(define landed-trace
  '((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync) (send x1)
    (deliver x1 (applied 2 #t)) (drop x1 m1)))

(test-equal "slice 11, a wrong client, M5 for refusals alone (landed-any-mark): x1's applied answer from m0 settles it after the sync sent it again with m1, whose copy is lost: x1 is in no file now serving; only S6 sees it, and the right client, sent the same, keeps x1 unresolved"
  `((violated (S6) ,landed-trace) () ())
  (attempt (lambda ()
             (let ((wrong (model-config scenario-replace (marked-settings '((flags . (landed-any-mark))))))
                   (wrong-before-s6 (model-config scenario-replace '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2))
                                                                     (flags . (landed-any-mark))))))
               (list (verdict (model-explore wrong)) (replayed wrong-before-s6 landed-trace)
                     (replayed mark-cfg (with-ask landed-trace 'x1)))))))

(test-equal "slice 11, a wrong client, M5 but for a link's kept answer (kept-any-mark): x1's PUT answered kept by m0 settles it after the sync sent it again with m1, whose copy is lost: the file now serving has no link, and the client takes its intent for met; only S6k sees it, and the right client, sent the same, keeps x1 unresolved"
  `((violated (S6k) ,kept-trace) () () ())
  (attempt (lambda ()
             (let* ((wrong (model-config scenario-link (marked-settings '((flags . (kept-any-mark))))))
                    (wrong-before-s6k (model-config scenario-link '((restores . 1) (properties . (S1 S2m S3 S4m S5 S6 R1 R2))
                                                                    (flags . (kept-any-mark)))))
                    (right (model-config scenario-link (marked-settings '()))))
               (list (verdict (model-explore wrong)) (replayed wrong-before-s6k kept-trace)
                     (server-links (world-server (end-world wrong kept-trace)))
                     (replayed right (with-ask kept-trace 'x1)))))))

(define unlink-kept-trace
  '((send x1) (arrive x1) (deliver x1 (applied #f #t)) (peer unlink A "related" P) (next x2) (send x2) (arrive x2)
    (restore) (peer link A "related" P) (send x2) (arrive x2) (deliver x2 (refused restored #t m1)) (sync) (send x2)
    (deliver x2 (refused not_found #t)) (drop x2 m1)))

(test-equal "slice 11, kept-any-mark, the unlink's mirror: x2's unlink, answered 404 by m0, settles it kept after the sync sent it again with m1, whose copy is lost, while the peer made the link in m1: the client takes the link for gone, and it is there (S6k); the right client, sent the same, keeps x2 unresolved"
  '((S6k) ((A "related" P)) () unknown)
  (attempt (lambda ()
             (let ((wrong (model-config scenario-link (marked-settings '((flags . (kept-any-mark))))))
                   (right (model-config scenario-link (marked-settings '()))))
               (list (replayed wrong unlink-kept-trace)
                     (server-links (world-server (end-world wrong unlink-kept-trace)))
                     (replayed right (with-ask unlink-kept-trace 'x2))
                     (belief-of right (end-world right (with-ask unlink-kept-trace 'x2)) 'x2))))))

;;; The wrong servers and clients, each caught: its shortest violation

;; wrong-cases : (Listof (List String Settings (Listof Symbol) Trace))
;; Each wrong server and client on replace: its settings over
;; marked-settings, what it breaks, and its shortest trace.
(define wrong-cases
 '(("today's build, the mark shown and never judged (mark-ignored): x1's copy with m0 lands in m1, and its 412 from m0, x1's own mark, says never (S2m)"
    ((server . mark-ignored)) (S2m)
    ((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
   ("today's build, S3 alone: the plan's nine steps, x2 written blind"
    ((server . mark-ignored) (properties . (S3)) (final . #f)) (S3)
    ((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
     (restore) (peer write A) (send x2) (arrive x2)))
   ("the mark judged after the write (mark-after): x1 written, and answered restored (R2)"
    ((server . mark-after)) (R2) ((restore) (send x1) (arrive x1)))
   ("mark-after, R2 and S3 left out: x1's copy with m0 written in m1, and its 412 from m0, x1's own mark, says never (S2m)"
    ((server . mark-after) (properties . (S1 S2m S4m S5 R1))) (S2m)
    ((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
   ("the mark judged before the request ID (mark-first): a true replay refused restored (R2)"
    ((server . mark-first)) (R2)
    ((restore) (send x1) (arrive x1) (send x1) (deliver x1 (refused restored #t m1)) (sync)
     (ask x1 (unknown unknown_request m1)) (send x1) (arrive x1 m1) (arrive x1)))
   ("the mark taken as the answer is delivered (mark-late): an answer from m0 labelled m1, believed of the file now (S2m)"
    ((server . mark-late)) (S2m) ((send x1) (arrive x1) (restore) (deliver x1 (applied 2 #t m1))))
   ("one mark for the whole copy, from any answer (one-mark): an old answer's mark taken back, its landing from m0 settles x1, whose copy with m1 was lost (S6)"
    ((flags . (one-mark))) (S6)
    ((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (send x1)
     (deliver x1 (applied 2 #t)) (drop x1 m1)))
   ("one-mark, S3 alone: x2's revision from m0 sent with m1, unread, written blind"
    ((flags . (one-mark)) (properties . (S3)) (final . #f)) (S3)
    ((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2) (restore)
     (peer write A) (send x2) (arrive x2) (deliver x2 (refused restored #t m1)) (send x2) (arrive x2 m1)))
   ("the old revision sent with the new mark, unread (no-reread): an old answer's mark taken for the file's at its next sync, and its landing from m0 settles x1, whose copy with m1 was lost (S6)"
    ((flags . (no-reread))) (S6)
    ((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
     (deliver x1 (applied 2 #t)) (send x1) (drop x1 m1) (sync)))
   ("no-reread, S3 alone: x2's revision from m0 sent with m1 after the restored refusal, unread, written blind"
    ((flags . (no-reread)) (properties . (S3)) (final . #f)) (S3)
    ((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2) (restore)
     (peer write A) (send x2) (arrive x2) (deliver x2 (refused restored #t m1)) (sync) (send x2) (arrive x2 m1)))
   ("limit: a client that sends no mark (no-mark) still loses the write: the nine steps, x2 written blind (S3)"
    ((flags . (no-mark)) (properties . (S3)) (final . #f)) (S3)
    ((peer write A) (send x1) (arrive x1 none) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
     (restore) (peer write A) (send x2) (arrive x2 none)))))

(for-each
 (lambda (case)
   (test-equal (s+ "slice 11, " (car case) ": violated, with its shortest trace")
     (list 'violated (caddr case) (cadddr case))
     (explored scenario-replace (marked-settings (cadr case)))))
 wrong-cases)

;;; A backup taken at any step (the closing review's B1), and N10. Until
;;; now every restore put back the run's start. (backup . any): the
;;; (backup) step takes the server as it is, once a run, and (restore)
;;; puts it back with a mark it never had. A backup that holds the
;;; client's own write, its answer lost, broke the sync as N9 had it
;;; (now the wrong client no-sync-lookup): the replay with m1 that tells
;;; the truth settled nothing (x1 was sent with m0), and the read, which
;;; holds x1's own text, was not x1's base: x1 lost, never, though it
;;; landed. N10: the sync holds such a request back, judged under the
;;; sync's mark, until the file now serving settles it, by an answer it
;;; already holds (that replay) or by the lookup.

(define backup-cfg (mark-cfg-with '((backup . any))))

(test-equal "clause, (backup . any): (backup) is offered, once a run, and no restore before it; (restore) puts back the server as the backup took it, x1's write in it, with m1"
  '((#t #f) (#f #t) m1 (A 2 active #f (a0 x1) "note") x1)
  (attempt (lambda ()
             (let* ((labels (lambda (w) (map car (model-next backup-cfg w))))
                    (has? (lambda (w l) (and (member l (labels w)) #t)))
                    (w0 (model-start backup-cfg))
                    (w1 (end-world backup-cfg '((send x1) (arrive x1) (backup))))
                    (w2 (end-world backup-cfg '((send x1) (arrive x1) (backup) (peer write A) (restore)))))
               (list (list (has? w0 '(backup)) (has? w0 '(restore)))
                     (list (has? w1 '(backup)) (has? w1 '(restore)))
                     (server-mark (world-server w2)) (assq 'A (server-nodes (world-server w2)))
                     (list-ref (car (server-changes (world-server w2))) 6))))))

;; b1 : Trace     the closing review's eight steps, the backup taken after x1 landed
(define b1
  '((send x1) (arrive x1) (lose x1 (applied 2 #t)) (backup) (restore) (send x1) (arrive x1)
    (deliver x1 (replay 2 #t m1)) (sync)))

(define no-lookup (lambda (more) (marked-settings (append more '((flags . (no-sync-lookup)) (backup . any) (copies . 1))))))

(test-equal "B1, a wrong client, the sync as N9 had it (no-sync-lookup), a backup taken after x1 landed: the replay with m1 settles nothing, the read is not x1's base, and x1 is lost, never, though it landed (S2m): the shortest"
  (list 'violated '(S2m) b1)
  (explored scenario-replace (no-lookup '())))

(test-equal "B1, no-sync-lookup, S3 alone: x1's merge applies x1's own edit a second time: the shortest"
  (list 'violated '(S3) (append b1 '((merge x1 x2) (send x2) (arrive x2 m1))))
  (explored scenario-replace (no-lookup '((properties . (S3)) (final . #f)))))

(test-equal "B1, no-sync-lookup, a create: lost though it landed, and the client takes its own node for another's (S2m, S4m): the shortest"
  '(violated (S2m S4m) ((send x1) (arrive x1) (lose x1 (applied 1 #t)) (backup) (restore) (send x1) (arrive x1)
                        (deliver x1 (replay 1 #t m1)) (sync)))
  (explored scenario-create (no-lookup '())))

(test-equal "B1, no-sync-lookup, free to give up: x1 given up, its lookup's found with m1 not written down (M4), and the sync makes it lost, never, though it landed (S2m): the shortest"
  '(violated (S2m) ((send x1) (arrive x1) (backup) (restore) (give-up x1) (ask x1 (found 2 m1)) (sync)))
  (explored scenario-replace (marked-settings '((flags . (no-sync-lookup give-up)) (backup . any) (copies . 1)))))

(test-equal "B1, the right client (N10): x1 unknown before the sync; the sync judges it under m1, and the replay with m1 it holds settles it, landed at 2; nothing breaks"
  '(unknown (landed 2) ())
  (attempt (lambda ()
             (let ((cfg (mark-cfg-with '((backup . any) (copies . 1)))))
               (list (belief-of cfg (end-world cfg (reverse (cdr (reverse b1)))) 'x1)
                     (belief-of cfg (end-world cfg b1) 'x1)
                     (replayed cfg b1))))))

(test-equal "B1, the right client free to give up (N10): x1 given up, its lookup's found with m1 not written down before the sync (M4); after it, x1 is held back and the lookup's found with m1 settles it, landed at 2; nothing breaks"
  '((landed 2) ())
  (attempt (lambda ()
             (let ((cfg (mark-cfg-with '((backup . any) (copies . 1) (flags . (give-up)))))
                   (t '((send x1) (arrive x1) (backup) (restore) (give-up x1) (ask x1 (found 2 m1)) (sync)
                        (ask x1 (found 2 m1)))))
               (list (belief-of cfg (end-world cfg t) 'x1) (replayed cfg t))))))

(test-equal "N10's finality: unknown_request after the sync is final only when no copy of the request is without a mark: a client whose copies carry none before its first sync (unmarked-before-sync) takes a given-up x1 for never, and its unmarked copy lands (S2m): the shortest"
  '(violated (S2m) ((restore) (send x1) (give-up x1) (ask x1 (unknown unknown_request m1)) (sync)
                    (ask x1 (unknown unknown_request m1)) (arrive x1 none)))
  (explored scenario-replace (marked-settings '((flags . (unmarked-before-sync give-up)) (copies . 1)
                                                 (properties . (S2m)) (final . #f)))))

(test-equal "N10's finality: a copy of x1 with m0 still on its way when the lookup answers unknown_request with m1 is refused restored when it arrives, and x1, sent again with m1, is not settled by it; nothing breaks"
  '(((answer x1 (refused restored #t m1) 1002)) m1 unknown ())
  (attempt (lambda ()
             (let* ((t '((send x1) (send x1) (restore) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
                         (ask x1 (unknown unknown_request m1)) (arrive x1)))
                    (w (end-world mark-cfg t)))
               (list (world-wire w) (entry-mark (client-entry (world-client w) 'x1)) (belief-of mark-cfg w 'x1)
                     (replayed mark-cfg t))))))

(test-equal "N10's finality: two restores of the one backup, each with a mark the file never had (as techo restore marks it afresh): every property holds, with no cycle"
  '(ok)
  (explored scenario-replace (marked-settings '((restores . 2) (backup . any) (copies . 1)))))

(test-equal "N10's finality: a wrong restore that puts back the backup's own mark (never techo restore's): a mark no longer names one file, and S2m breaks at the restore: the shortest"
  '(violated (S2m) ((backup) (send x1) (arrive x1) (deliver x1 (applied 2 #t)) (restore)))
  (explored scenario-replace (marked-settings '((restores . 2) (backup . any) (copies . 1) (restore-mark . kept)
                                                 (final . #f)))))

(test-equal "B2, a wrong client that compares the base by revision and content alone (revision-content), the move with a third parent (move3): after the lookup's unknown_request, x2's move, its base A under P2, is sent again over another device's move of A under P at the same revision (S3): the shortest"
  '(violated (S3) ((peer move A P2) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
                   (restore) (peer move A P) (send x2) (arrive x2) (deliver x2 (refused restored #t m1)) (sync)
                   (ask x2 (unknown unknown_request m1)) (send x2) (arrive x2 m1)))
  (explored scenario-move3 (marked-settings '((flags . (revision-content)) (copies . 1)))))

(test-equal "B2's sibling, a wrong client that compares the base without its state (no-state), A trashed or archived by the peer (states): x2, merged onto A trashed at revision 2, is sent again after the restore over A archived at revision 2, same content and parent, where a write is allowed (S3): the shortest"
  '(violated (S3) ((peer trash A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
                   (restore) (peer archive A) (send x2) (arrive x2) (deliver x2 (refused restored #t m1)) (sync)
                   (ask x2 (unknown unknown_request m1)) (send x2) (arrive x2 m1)))
  (explored scenario-states (marked-settings '((flags . (no-state)) (copies . 1)))))

;;; The right server and client, with M5 and N10, one restore of the run's
;;; start: every property holds, S6 and S6k too. What M5 is for needs two
;;; copies in flight: an old copy's answer still on its way when the sync
;;; sends the request again. So two copies on replace and create, and on
;;; link with one peer act, enough to reach kept-any-mark's trace (its full
;;; space, two peer acts, held before N10: 2,270,341 worlds, 146 s); one
;;; copy on the other scenarios, whose spaces with two are too large here
;;; (replace-twice ran past ten minutes). Free to give one request up, one
;;; copy, on replace, create, link and move; cut: trash-purge and two-nodes
;;; (1,400,368 worlds, 59 s, and 3,090,754, 139 s, before M5, S6, S6k and
;;; N10). The same with a backup at any step: tests/test-request-backup.sps.
(for-each
 (lambda (case)
   (test-equal (s+ "slice 11, right: " (car case) ", one restore, the client with M5 " (cadr case)
                   ": S1, S2m, S3, S4m, S5, S6, S6k, R1, R2 and the final check hold, with no cycle")
     '(ok)
     (explored (scenario-of-name (car case)) (marked-settings (caddr case)))))
 '(("replace" "keeping every request, two copies in flight" ())
   ("create" "keeping every request, two copies in flight" ())
   ("replace-twice" "keeping every request, one copy in flight" ((copies . 1)))
   ("link" "keeping every request, one copy in flight" ((copies . 1)))
   ("link" "keeping every request, two copies in flight, one peer act" ((peer . 1)))
   ("move" "keeping every request, one copy in flight" ((copies . 1)))
   ("trash-purge" "keeping every request, one copy in flight" ((copies . 1)))
   ("two-nodes" "keeping every request, one copy in flight" ((copies . 1)))
   ("create-purged" "keeping every request, one copy in flight" ((copies . 1)))
   ("create-replace" "keeping every request, one copy in flight" ((copies . 1)))
   ("move3" "keeping every request, one copy in flight" ((copies . 1)))
   ("states" "keeping every request, one copy in flight" ((copies . 1)))
   ("replace" "free to give one request up, one copy in flight" ((flags . (give-up)) (copies . 1)))
   ("create" "free to give one request up, one copy in flight" ((flags . (give-up)) (copies . 1)))
   ("link" "free to give one request up, one copy in flight" ((flags . (give-up)) (copies . 1)))
   ("move" "free to give one request up, one copy in flight" ((flags . (give-up)) (copies . 1)))))

;;; The export (slice 11): the restore runs' files. Only they show the
;;; marks; slice 10's files are as they were, byte for byte.

;; fnv : String -> Natural     FNV-1a, 32 bits, over each character's code
(define (fnv s)
  (let loop ((i 0) (h 2166136261))
    (if (= i (string-length s))
        h
        (loop (+ i 1) (bitwise-and #xFFFFFFFF (* (bitwise-xor h (char->integer (string-ref s i))) 16777619))))))

;; baseline : (Listof (List String Natural Natural))
;; Each of slice 10's files, the length of its text and its FNV-1a, as
;; `make request-traces` wrote it before slice 11 (each file's text but
;; its last newline; taken 2026-12-03 from that copy). depth-trash-purge
;; was taken again on 2026-12-25: a node's echoed wrong_state is final
;; there now (the guide's rule 3), so the beliefs it shows changed.
(define baseline
  '(("depth-replace" 339098 1798921326) ("depth-replace-twice" 401830 3676030242)
    ("depth-create" 385995 1871748446) ("depth-link" 333356 1630086646) ("depth-move" 484766 957678409)
    ("depth-create-purged" 417345 2845778571) ("depth-two-nodes" 553190 1687913947)
    ("depth-trash-purge" 466476 4116090891) ("depth-create-replace" 66191 374525900)
    ("rule-9" 15033 2455143823) ("l2" 3116 1599599549) ("v1" 3393 2462056313) ("v2" 5783 4175980833)
    ("v3" 3657 2796570370) ("v4" 4305 2000459307) ("v6" 3242 2339502674) ("v7" 1773 341373076)
    ("own" 4491 2668789829) ("limits" 3604 49089544) ("upgrade" 26992 503147201) ("reused" 3464 3358376117)))

(test-equal "export, slice 11: every file of slice 10's is as it was, byte for byte: its text's length and FNV-1a are those it had before slice 11"
  baseline
  (attempt (lambda ()
             (let loop ((bs baseline) (acc '()))
               (if (null? bs)
                   (reverse acc)
                   (let ((s (json->string (export-file (car (car bs))))))
                     (loop (cdr bs) (cons (list (car (car bs)) (string-length s) (fnv s)) acc))))))))

(test-equal "export, slice 11: the files: slice 10's twenty-one, then the restore runs' six, which alone show the marks"
  '(27 ("depth-restore-replace" "depth-restore-create" "depth-restore-link" "restore-hole" "restore-clients"
        "restore-limits")
       #t)
  (attempt (lambda ()
             (list (length export-names) (list-tail export-names 21) (equal? (list-tail export-names 21) mark-files)))))

(for-each
 (lambda (n)
   (test-equal (s+ "export, slice 11: " (named-name n) ": its steps, written as JSON with the marks and read back, are its labels")
     (named-trace n)
     (attempt (lambda ()
                (steps->labels (string->json (json->string (list->vector (trace-steps (named-config n) (named-trace n) #t)))))))))
 restore-traces)

(for-each
 (lambda (n)
   (test-equal (s+ "export, slice 11: " (named-name n) ": its trace, replayed from the start, breaks "
                   (if (null? (named-expect n)) "nothing" "it"))
     (named-expect n)
     (replayed (named-config n) (named-trace n))))
 restore-traces)

;; held : (Listof (List String Settings Trace))
;; The traces this suite holds, each with its scenario and settings: the
;; explorer's shortest (any-mark's, landed-any-mark's, kept-any-mark's and
;; every wrong case's), and the two it replays (the hole, the unlink's
;; mirror).
(define held-shortest
  (append (list (list "replace" any-mark-settings any-mark-trace)
                (list "replace" (marked-settings '((flags . (landed-any-mark)))) landed-trace)
                (list "link" (marked-settings '((flags . (kept-any-mark)))) kept-trace))
          (map (lambda (c) (list "replace" (marked-settings (cadr c)) (cadddr c))) wrong-cases)))
(define held-given
  (list (list "replace" (marked-settings '()) hole)
        (list "link" (marked-settings '((flags . (kept-any-mark)))) unlink-kept-trace)))

(test-equal "export, slice 11: each restore run's named trace is one this suite holds, its scenario and settings the same: the six shortest as the explorer's shortest, the two given as replayed"
  '(6 2 () ())
  (attempt (lambda ()
             (let ((key (lambda (n) (list (named-scenario n) (named-settings n) (named-trace n))))
                   (shortest (filter (lambda (n) (eq? (named-kind n) 'shortest)) restore-traces))
                   (given (filter (lambda (n) (eq? (named-kind n) 'given)) restore-traces)))
               (list (length shortest) (length given)
                     (map named-name (filter (lambda (n) (not (member (key n) held-shortest))) shortest))
                     (map named-name (filter (lambda (n) (not (member (key n) held-given))) given)))))))

;; traces-of : String -> (Listof Object)     every trace of the file NAME, its runs in order
(define (traces-of name)
  (apply append (map (lambda (r) (vector->list (cdr (assoc "traces" r))))
                     (vector->list (cdr (assoc "runs" (export-file name)))))))
(define (member-of o k) (let ((p (and (list? o) (assoc k o)))) (if p (cdr p) 'absent)))
(define (steps-of t) (vector->list (member-of t "steps")))

(test-equal "export, slice 11: the hole's file: the restore gives the file m1; x2's copy carries m0 and is answered 412 restored, with the echo and m1; at the end the file has m1, and x2 is unresolved, still sent with m0"
  '((("step" . "restore") ("mark" . "m1"))
    ("m0" 412 "restored" #t "m1")
    "m1" ("unknown" "m0"))
  (attempt (lambda ()
             (let* ((t (car (traces-of "restore-hole"))) (steps (steps-of t))
                    (arrive (list-ref steps 8)) (a (member-of arrive "answer"))
                    (end (member-of t "end"))
                    (x2 (find (lambda (b) (equal? (member-of b "id") "x2")) (vector->list (member-of end "requests")))))
               (list (list-ref steps 5)
                     (list (member-of arrive "mark") (member-of a "status") (member-of a "code") (member-of a "echo")
                           (member-of a "mark"))
                     (member-of end "mark")
                     (list (member-of x2 "belief") (member-of x2 "mark")))))))

(test-equal "export, slice 11: any-mark's trace: the sync reads A, back at revision 1, with m1; x1 is then sent with m1; the 412 delivered after it was made in m0 and shows m0"
  '((("step" . "sync") ("mark" . "m1")
     ("reads" . #((("node" . "A") ("head" ("revision" . 1) ("content" . #("a0")) ("state" . "active") ("parent" . null))))))
    (("step" . "send") ("id" . "x1") ("mark" . "m1"))
    "m0")
  (attempt (lambda ()
             (let* ((t (find (lambda (t) (string=? (member-of t "name") (named-name (list-ref restore-traces 1))))
                             (traces-of "restore-clients")))
                    (steps (steps-of t)))
               (list (list-ref steps 7) (list-ref steps 8) (member-of (member-of (list-ref steps 10) "answer") "mark"))))))

(test-equal "export, slice 11: the restore depth runs: in each, some trace restores, some syncs, some copy is answered 412 restored with m1, some copy is sent with m1, and every trace reads back as the trace explored"
  '((#t #t #t #t #t) (#t #t #t #t #t) (#t #t #t #t #t))
  (attempt (lambda ()
             (map (lambda (run)
                    (let* ((cfg (model-config (scenario-of-name (cadr run)) (caddr run)))
                           (explored (explore-traces (model-start cfg) (lambda (w) (model-next cfg w)) (cadddr run)
                                                     model-hash))
                           (ts (traces-of (car run)))
                           (all-steps (apply append (map steps-of ts)))
                           (step? (lambda (name) (exists (lambda (s) (equal? (member-of s "step") name)) all-steps))))
                      (list (step? "restore") (step? "sync")
                            (exists (lambda (s) (let ((a (member-of s "answer")))
                                                  (and (equal? (member-of s "step") "arrive")
                                                       (equal? (member-of a "code") "restored")
                                                       (equal? (member-of a "status") 412)
                                                       (equal? (member-of a "mark") "m1"))))
                                    all-steps)
                            (exists (lambda (s) (and (equal? (member-of s "step") "send") (equal? (member-of s "mark") "m1")))
                                    all-steps)
                            (equal? (map (lambda (t) (steps->labels (string->json (json->string (member-of t "steps"))))) ts)
                                    explored))))
                  restore-depth-runs))))


(display (s+ "request mark: " (number->string (hashtable-ref worlds 'total 0))
             " distinct worlds explored in the runs that hold, "
             (number->string (- (real-time) started)) " ms in all\n"))

(test-end "request-mark")

(exit (suite-exit-status runner))
