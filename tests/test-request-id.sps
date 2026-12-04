#!r6rs
;;; The request-id suite: slice 10's pure core, (techo request-id). All pure.
;;;
;;;   the header        parse-request-id over every shape the plan names
;;;                     (one value, trimmed, lower-case 8-4-4-4-12 of any
;;;                     version and variant) and every shape it refuses;
;;;                     request-id->string, and the two round trips
;;;   the table         the request machine, written out here from the
;;;                     plan's "The machines": every row stepped, every cell
;;;                     that cannot happen raises, machine-problems with no
;;;                     end, every state reached, used never left
;;;   the made rows     request-made: 0 and 1 change rows, and more raising
;;;                     (the review's P7)
;;;   the op            request-op over the thirteen routes, against the
;;;                     op strings the store writes, read from the call
;;;                     sites in node-routes.sls and node-store.sls
;;;   same-request?     over every operation both ways: the row the store
;;;                     writes for the request is the same; each single
;;;                     difference is another (a link's revision is not
;;;                     compared: P7)
;;;   request-command   the lookup's verdict before the work
;;;   the diagram       .plans/machines/request.md is what the table renders
;;;
;;; Everything that can raise is computed under `attempt`, and a raise comes
;;; out as a value the expectation never is.
(import (rnrs)
        (srfi :64)
        (only (chezscheme) make-list)
        (techo-testing)
        (techo machine)
        (only (techo nodes) event-op lifecycle-events link-events)
        (only (techo tasks) task-events)
        (techo request-id))

(define runner (test-runner-simple))
(test-runner-current runner)

;; attempt : (-> A) -> (U A (List 'raised String))
(define (attempt thunk)
  (guard (e (#t (list 'raised (describe e))))
    (thunk)))

;; raised-as : (-> Any) -> (U (List Symbol String (Listof Any)) 'no-raise (List 'other String))
;; An assertion violation as its who, its message and its irritants;
;; 'no-raise when nothing was raised; any other raise as (other text).
(define (raised-as thunk)
  (guard (e ((and (assertion-violation? e) (who-condition? e) (message-condition? e))
             (list (condition-who e) (condition-message e)
                   (if (irritants-condition? e) (condition-irritants e) '())))
            (#t (list 'other (describe e))))
    (thunk)
    'no-raise))

;; raised-who : (-> Any) -> (U Symbol 'no-raise (List 'other String))
(define (raised-who thunk)
  (let ((r (raised-as thunk)))
    (if (and (pair? r) (symbol? (car r)) (not (eq? (car r) 'other))) (car r) r)))

;; repeat : Natural A -> (Listof A)
(define (repeat n x) (if (= n 0) (quote ()) (cons x (repeat (- n 1) x))))

(define (read-file path)
  (attempt (lambda () (call-with-input-file path get-string-all))))

(define (string-index-of hay needle)
  (let ((n (string-length needle)) (h (string-length hay)))
    (let loop ((i 0))
      (cond ((> (+ i n) h) #f)
            ((string=? (substring hay i (+ i n)) needle) i)
            (else (loop (+ i 1)))))))

(test-begin "request-id")

;;; The header: parse-request-id

(define v7-text "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b")
(define v7-bytes #vu8(#x01 #x93 #xa1 #xb2 #xc3 #xd4 #x7e #x5f #x8a #x9b #x0c #x1d #x2e #x3f #x4a #x5b))

(test-equal "header: none is #f"
  #f
  (attempt (lambda () (parse-request-id '()))))

(test-equal "header: one lower-case UUID is its 16 bytes"
  v7-bytes
  (attempt (lambda () (parse-request-id (list v7-text)))))

(test-equal "header: spaces and tabs around the value are trimmed, as precondition trims"
  (list v7-bytes v7-bytes v7-bytes)
  (attempt (lambda ()
             (map (lambda (s) (parse-request-id (list s)))
                  (list (string-append "  " v7-text)
                        (string-append v7-text "\t ")
                        (string-append "\t" v7-text "  "))))))

(test-equal "header: any version and any variant (K4): v4, v1, the nil UUID, the max UUID, variant bits 0 and 7"
  (list #vu8(#x55 #x0e #x84 #x00 #xe2 #x9b #x41 #xd4 #xa7 #x16 #x44 #x66 #x55 #x44 #x00 #x00)
        #vu8(#x6b #xa7 #xb8 #x10 #x9d #xad #x11 #xd1 #x80 #xb4 #x00 #xc0 #x4f #xd4 #x30 #xc8)
        (make-bytevector 16 0)
        (make-bytevector 16 255)
        #vu8(#x12 #x34 #x56 #x78 #x9a #xbc #xfd #xef #x01 #x23 #x45 #x67 #x89 #xab #xcd #xef)
        #vu8(#x12 #x34 #x56 #x78 #x9a #xbc #xfd #xef #xe1 #x23 #x45 #x67 #x89 #xab #xcd #xef))
  (attempt (lambda ()
             (map (lambda (s) (parse-request-id (list s)))
                  '("550e8400-e29b-41d4-a716-446655440000"
                    "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
                    "00000000-0000-0000-0000-000000000000"
                    "ffffffff-ffff-ffff-ffff-ffffffffffff"
                    "12345678-9abc-fdef-0123-456789abcdef"
                    "12345678-9abc-fdef-e123-456789abcdef")))))

(test-equal "header: a node id's text is an ID too"
  v7-bytes
  (attempt (lambda () (parse-request-id (list v7-text)))))

(define refused-values
  (list (list "upper case" (list "0193A1B2-C3D4-7E5F-8A9B-0C1D2E3F4A5B"))
        (list "one capital" (list "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5B"))
        (list "the header twice, the same value" (list v7-text v7-text))
        (list "the header twice, two values" (list v7-text "550e8400-e29b-41d4-a716-446655440000"))
        (list "two in one field" (list (string-append v7-text ", " v7-text)))
        (list "35 characters" (list "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5"))
        (list "37 characters" (list "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b0"))
        (list "a dash moved" (list "0193a1b-2c3d4-7e5f-8a9b-0c1d2e3f4a5b"))
        (list "no dashes" (list "0193a1b2c3d47e5f8a9b0c1d2e3f4a5b"))
        (list "a colon for a dash" (list "0193a1b2:c3d4-7e5f-8a9b-0c1d2e3f4a5b"))
        (list "braces" (list (string-append "{" v7-text "}")))
        (list "a urn" (list (string-append "urn:uuid:" v7-text)))
        (list "a letter past f" (list "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5g"))
        (list "a space inside" (list "0193a1b2-c3d4-7e5f-8a9b 0c1d2e3f4a5b"))
        (list "an empty value" (list ""))
        (list "spaces only" (list "   "))
        (list "a newline around it, which is no OWS" (list (string-append v7-text "\n")))
        (list "a non-breaking space around it" (list (string-append "\xa0;" v7-text)))
        (list "a full-width digit" (list "0193a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5\xff15;"))
        (list "a string, not a list" v7-text)
        (list "a number in the list" (list 7))
        (list "#f" #f)
        (list "a vector" (vector v7-text))
        (list "an improper list" (cons v7-text v7-text))))

(for-each
 (lambda (case)
   (test-equal (string-append "header: refused, " (car case))
     'invalid
     (attempt (lambda () (parse-request-id (cadr case))))))
 refused-values)

;;; request-id->string

(test-equal "string: the 36 characters, lower case"
  v7-text
  (attempt (lambda () (request-id->string v7-bytes))))

(test-equal "string: 0 and 255 bytes, the nil and the max UUID"
  '("00000000-0000-0000-0000-000000000000" "ffffffff-ffff-ffff-ffff-ffffffffffff")
  (attempt (lambda () (map request-id->string (list (make-bytevector 16 0) (make-bytevector 16 255))))))

;; Every byte value, in every position, at least once: byte j of the i-th
;; id is (i * 16 + j * 7) mod 256.
(define many-ids
  (let loop ((i 0) (acc '()))
    (if (= i 256)
        (reverse acc)
        (let ((bv (make-bytevector 16 0)))
          (let fill ((j 0))
            (when (< j 16)
              (bytevector-u8-set! bv j (mod (+ (* i 16) (* j 7)) 256))
              (fill (+ j 1))))
          (loop (+ i 1) (cons bv acc))))))

(test-equal "string: parse-request-id reads back every id written, 256 of them covering every byte"
  '()
  (attempt (lambda ()
             (filter (lambda (bv) (not (equal? (parse-request-id (list (request-id->string bv))) bv)))
                     many-ids))))

(test-equal "string: every text written is lower case and of the shape, and written back the same"
  '()
  (attempt (lambda ()
             (filter (lambda (bv)
                       (let ((s (request-id->string bv)))
                         (not (and (= (string-length s) 36)
                                   (string=? s (string-downcase s))
                                   (equal? (map (lambda (i) (string-ref s i)) '(8 13 18 23))
                                           '(#\- #\- #\- #\-))
                                   (string=? (request-id->string (parse-request-id (list s))) s)))))
                     many-ids))))

(test-equal "string: what is no 16 bytes raises, who request-id->string, with no irritant"
  (map (lambda (x) (list 'request-id->string "a request ID is 16 bytes" '())) '(1 2 3 4))
  (map (lambda (x) (raised-as (lambda () (request-id->string x))))
       (list (make-bytevector 15 0) (make-bytevector 17 0) v7-text #f)))

;;; The table, written out from the plan's "The machines" (the brief's names)

;; Slice 11 adds the mark's three events (its plan; in the job the key, then
;; the ID, then the mark, then the node), asked of an ID no row holds: an
;; absent mark or the file's own applies, another is refused restored. A
;; used ID is judged by its row and never by the mark: a replay, or
;; request_id_reused, whatever mark it sends.
(define the-table
  '((unused mark-absent unused apply)
    (unused mark-same unused apply)
    (unused mark-other unused refuse-restored)
    (unused changed used stamp)
    (unused unchanged unused nothing)
    (used same used replay)
    (used other used refuse-reused)))

(define the-events '(mark-absent mark-same mark-other changed unchanged same other))

(define the-cant-happen
  '((unused same) (unused other) (used mark-absent) (used mark-same) (used mark-other)
    (used changed) (used unchanged)))

(test-equal "table: the states and the events"
  (list '(unused used) the-events)
  (attempt (lambda () (list request-states request-events))))

(test-equal "table: the rows are exactly the plan's, in its order"
  the-table
  (attempt (lambda () (map (lambda (r) (list (car r) (cadr r) (caddr r) (cadddr r))) request-rows))))

(test-equal "table: the seven cells that cannot happen, each with its reason"
  (list the-cant-happen #t)
  (attempt (lambda ()
             (list (map (lambda (c) (list (car c) (cadr c))) request-cant-happen)
                   (for-all (lambda (c) (and (string? (caddr c)) (> (string-length (caddr c)) 10)))
                            request-cant-happen)))))

(define (request-problems rows)
  (attempt (lambda () (machine-problems (make-machine rows) '(unused) #f request-cant-happen))))

(test-equal "table: machine-problems, start unused, no end, the seven cells listed, answers (), over seven rows"
  '(7 ())
  (list (attempt (lambda () (length request-rows))) (request-problems request-rows)))

(test-equal "table: an empty list of ends names both states dead ends: #f is what says no end"
  '((dead-end unused) (dead-end used))
  (attempt (lambda () (machine-problems (make-machine request-rows) '(unused) '() request-cant-happen))))

;; rows-events : (Listof Row) -> (Listof Symbol)     each event once, in the rows' order
(define (rows-events rows)
  (fold-left (lambda (acc r) (if (memq (cadr r) acc) acc (append acc (list (cadr r))))) '() rows))

(test-equal "table: the rows' events are request-events, in order: no event is left without a row"
  the-events
  (attempt (lambda () (rows-events request-rows))))

;; Each event has one row here, so dropping a row drops its event, and
;; machine-problems, which reads the events from the rows, sees no gap. The
;; test above is what catches it.
(define dropped
  (filter (lambda (r) (not (and (eq? (car r) 'used) (eq? (cadr r) 'same)))) request-rows))

(test-equal "table: dropping used + same hides from machine-problems; the rows' events, held to request-events, catch it"
  '(() (mark-absent mark-same mark-other changed unchanged other))
  (list (request-problems dropped) (attempt (lambda () (rows-events dropped)))))

(test-equal "table: a row for a cell that cannot happen is reported"
  '((listed-but-has-row used changed))
  (request-problems (append request-rows (list (list 'used 'changed 'used 'stamp (lambda (d e) d))))))

(test-equal "table: pointing changed back at unused leaves used unreachable"
  '((unreachable used))
  (request-problems (map (lambda (r)
                           (if (eq? (cadr r) 'changed)
                               (list 'unused 'changed 'unused 'stamp (car (cddddr r)))
                               r))
                         request-rows)))

(test-equal "table: every state is reached from unused"
  '(unused used)
  (attempt (lambda ()
             (let loop ((seen '(unused)))
               (let ((more (filter (lambda (s) (not (memq s seen)))
                                   (map caddr (filter (lambda (r) (memq (car r) seen)) request-rows)))))
                 (if (null? more) seen (loop (append seen (list (car more))))))))))

(test-equal "table: used is never left: every row from used goes to used"
  '(#t 2)
  (attempt (lambda ()
             (let ((from-used (filter (lambda (r) (eq? (car r) 'used)) request-rows)))
               (list (for-all (lambda (r) (eq? (caddr r) 'used)) from-used) (length from-used))))))

(test-equal "table: only stamp moves the state; apply, refuse-restored, nothing, replay and refuse-reused change nothing"
  '((apply unused unused) (apply unused unused) (refuse-restored unused unused) (stamp unused used)
    (nothing unused unused) (replay used used) (refuse-reused used used))
  (attempt (lambda () (map (lambda (r) (list (cadddr r) (car r) (caddr r))) request-rows))))

;; Every one of the fourteen cells, stepped: a row's next state and command,
;; or an assertion violation who machine-step for a cell that cannot happen.
(for-each
 (lambda (s)
   (for-each
    (lambda (e)
      (test-equal (string-append "step: " (symbol->string s) " + " (symbol->string e))
        (let ((row (find (lambda (r) (and (eq? (car r) s) (eq? (cadr r) e))) the-table)))
          (cond (row (list (caddr row) (cadddr row)))
                ((member (list s e) the-cant-happen) 'machine-step)
                (else 'missing-from-the-suites-table)))
        (let ((r (attempt (lambda () (call-with-values (lambda () (request-step s e)) list)))))
          (if (and (pair? r) (eq? (car r) 'raised))
              (raised-who (lambda () (request-step s e)))
              r))))
    the-events))
 '(unused used))

(test-equal "step: what is no state or no event raises, who machine-step"
  '(machine-step machine-step machine-step machine-step)
  (map (lambda (args) (raised-who (lambda () (apply request-step args))))
       (list (list 'unknown 'changed) (list 'used 'replay) (list "used" 'same) (list 'unused #f))))

;;; The made rows (P7)

(test-equal "made: no change row is unchanged, one is changed"
  '(unchanged changed)
  (attempt (lambda () (map request-made '(0 1)))))

(test-equal "made: two or more change rows, or what is no count, raise, who request-made, with no irritant"
  (map (lambda (x) (list 'request-made "a route that takes the header makes at most one change row" '()))
       '(1 2 3 4 5))
  (map (lambda (n) (raised-as (lambda () (request-made n)))) (list 2 7 -1 1.0 #f)))

(test-equal "made: unused stepped with made's event: one row stamps, none does nothing"
  '((used stamp) (unused nothing))
  (attempt (lambda ()
             (map (lambda (n) (call-with-values (lambda () (request-step 'unused (request-made n))) list))
                  '(1 0)))))

;;; The op: the route's operation and precondition to the change row's op

(test-equal "operations: the thirteen routes that take the header"
  '(put purge archive unarchive trash untrash done wontdo reopen move restore link unlink)
  (attempt (lambda () request-operations)))

;; The op strings, read from the call sites: node-store.sls's insert-node!
;; ("create"), purge-node! ("purge"), move-node! ("move"), insert-link!
;; ("link") and delete-link! ("unlink"); node-routes.sls's put-work
;; ("update"), restore-work ("restore"), task-work ((symbol->string
;; event)), lifecycle-work ((event-op event)).
(define op-table
  '((put create "create")
    (put 7 "update")
    (purge 7 "purge")
    (archive 7 "archive")
    (unarchive 7 "unarchive")
    (trash 7 "trash")
    (untrash 7 "untrash")
    (done 7 "done")
    (wontdo 7 "wontdo")
    (reopen 7 "reopen")
    (move 7 "move")
    (restore 7 "restore")
    (link #f "link")
    (unlink #f "unlink")))

(for-each
 (lambda (row)
   (test-equal (string-append "op: " (symbol->string (car row)) " with "
                              (if (symbol? (cadr row)) (symbol->string (cadr row))
                                  (if (cadr row) "a revision" "no precondition")))
     (caddr row)
     (attempt (lambda () (request-op (car row) (cadr row))))))
 op-table)

(test-equal "op: a lifecycle event's, a move's and a link's are event-op's; a task's its name"
  '(#t #t)
  (attempt (lambda ()
             (list (for-all (lambda (e) (string=? (request-op e (if (memq e link-events) #f 3)) (event-op e)))
                            (append lifecycle-events '(move) link-events))
                   (for-all (lambda (e) (string=? (request-op e 3) (symbol->string e))) task-events)))))

(test-equal "op: a precondition the route never has, or a route that takes no ID, raises, who request-op"
  (repeat 12 'request-op)
  (map (lambda (args) (raised-who (lambda () (apply request-op args))))
       (list (list 'put #f) (list 'put 0) (list 'link 7) (list 'unlink 'create)
             (list 'archive 'create) (list 'trash #f) (list 'restore 'create) (list 'done 2.5)
             (list 'move-children 7) (list 'retag 7) (list 'tags 7) (list "put" 7))))

;;; same-request? over every operation, both ways

(define node-a #vu8(1 147 161 178 195 212 126 95 138 155 12 29 46 63 74 91))
(define node-b #vu8(1 147 161 178 195 212 126 95 138 155 12 29 46 63 74 92))
(define target-p #vu8(1 147 161 178 195 212 126 95 138 155 12 29 46 63 75 1))
(define target-q #vu8(1 147 161 178 195 212 126 95 138 155 12 29 46 63 75 2))

;; A request of each operation: (node operation precondition type target)
(define requests
  (append
   (list (list node-a 'put 'create #f #f)
         (list node-a 'put 7 #f #f))
   (map (lambda (op) (list node-a op 7 #f #f))
        '(purge archive unarchive trash untrash done wontdo reopen move restore))
   (list (list node-a 'link #f "related" target-p)
         (list node-a 'unlink #f "related" target-p))))

;; row-of : Request Natural -> ChangeRow
;; The change row the store writes for REQUEST, as read from its call
;; sites: a create at revision 1, a node's other writes at the
;; precondition plus one, a link's at the source's revision as read,
;; here SOURCE-REVISION.
(define (row-of req source-revision)
  (let ((op (request-op (cadr req) (caddr req))))
    (list (car req) op
          (cond ((eq? (caddr req) 'create) 1)
                ((memq (cadr req) '(link unlink)) source-revision)
                (else (+ (caddr req) 1)))
          (list-ref req 3) (list-ref req 4))))

(define (link? req) (memq (cadr req) '(link unlink)))
(define (name-of req)
  (string-append (symbol->string (cadr req))
                 (cond ((eq? (caddr req) 'create) " create")
                       ((caddr req) " with If-Match")
                       (else ""))))

(test-equal "requests: fourteen, the thirteen routes with PUT's create and update"
  14
  (length requests))

(for-each
 (lambda (req)
   (test-equal (string-append "same: " (name-of req) ", the row it made, is the same request")
     #t
     (attempt (lambda () (same-request? (row-of req 3) req)))))
 requests)

(for-each
 (lambda (req)
   (test-equal (string-append "same: " (name-of req) ", the row on another node, is another")
     #f
     (attempt (lambda ()
                (let ((row (row-of req 3)))
                  (same-request? (cons node-b (cdr row)) req))))))
 requests)

(define all-ops (map caddr op-table))

(for-each
 (lambda (req)
   (test-equal (string-append "same: " (name-of req) ", the row of each of the thirteen other ops, is another")
     '()
     (attempt (lambda ()
                (let* ((row (row-of req 3)) (own (cadr row)))
                  (filter (lambda (op) (same-request? (list (car row) op (caddr row) (cadddr row) (list-ref row 4)) req))
                          (filter (lambda (op) (not (string=? op own))) all-ops)))))))
 requests)

(for-each
 (lambda (req)
   (if (link? req)
       (test-equal (string-append "same: " (name-of req) ", at any revision of its source, is the same (P7: no revision compared)")
         '(#t #t #t #t)
         (attempt (lambda () (map (lambda (r) (same-request? (row-of req r) req)) '(1 2 8 9007199254740993)))))
       (test-equal (string-append "same: " (name-of req) ", the row a revision off either way, or at the If-Match itself, is another")
         '(#f #f #f)
         (attempt (lambda ()
                    (let* ((row (row-of req 3)) (r (caddr row)))
                      (map (lambda (r2) (same-request? (list (car row) (cadr row) r2 (cadddr row) (list-ref row 4)) req))
                           (list (+ r 1) (if (> r 1) (- r 1) 3)
                                 (if (eq? (caddr req) 'create) 2 (caddr req))))))))))
 requests)

(for-each
 (lambda (req)
   (when (link? req)
     (test-equal (string-append "same: " (name-of req) ", another type or another target, is another")
       '(#f #f #f)
       (attempt (lambda ()
                  (let ((row (row-of req 3)))
                    (list (same-request? (list (car row) (cadr row) 3 "blocks" target-p) req)
                          (same-request? (list (car row) (cadr row) 3 "mentions" target-p) req)
                          (same-request? (list (car row) (cadr row) 3 "related" target-q) req))))))))
 requests)

(test-equal "same: a link and an unlink of one link are each other's other, either way"
  '(#f #f)
  (attempt (lambda ()
             (let ((link (list node-a 'link #f "related" target-p))
                   (unlink (list node-a 'unlink #f "related" target-p)))
               (list (same-request? (row-of unlink 3) link) (same-request? (row-of link 3) unlink))))))

(test-equal "same: a create and a replace of one node are each other's other, at revision 1"
  '(#f #f)
  (attempt (lambda ()
             (list (same-request? (list node-a "update" 1 #f #f) (list node-a 'put 'create #f #f))
                   (same-request? (list node-a "create" 2 #f #f) (list node-a 'put 1 #f #f))))))

(test-equal "same: what is no row or no request raises, who same-request?"
  (repeat 9 'same-request?)
  (map (lambda (args) (raised-who (lambda () (apply same-request? args))))
       (list (list (list node-a "update" 8 #f #f) (list node-a 'put #f #f #f))
             (list (list node-a "update" 8 #f #f) (list node-a 'link #f #f #f))
             (list (list node-a "update" 8 #f #f) (list node-a 'put 7 "related" target-p))
             (list (list node-a "update" 8 #f #f) (list (make-bytevector 15 0) 'put 7 #f #f))
             (list (list node-a "update" 8 #f #f) (list node-a 'move-children 7 #f #f))
             (list (list node-a "update" 0 #f #f) (list node-a 'put 7 #f #f))
             (list (list node-a 'update 8 #f #f) (list node-a 'put 7 #f #f))
             (list (list node-a "update" 8 #f) (list node-a 'put 7 #f #f))
             (list #f (list node-a 'put 7 #f #f)))))

;;; request-command: the lookup's verdict, before the work

(test-equal "command: no row is apply; the row this request made is replay; another row is refuse-reused"
  '(apply replay refuse-reused refuse-reused)
  (attempt (lambda ()
             (let ((req (list node-a 'put 7 #f #f)))
               (list (request-command #f req)
                     (request-command (list node-a "update" 8 #f #f) req)
                     (request-command (list node-a "update" 9 #f #f) req)
                     (request-command (list node-b "update" 8 #f #f) req))))))

(test-equal "command: a link's replay after its source moved on is a replay, not a refusal"
  'replay
  (attempt (lambda ()
             (request-command (list node-a "link" 2 "related" target-p)
                              (list node-a 'link #f "related" target-p)))))

(test-equal "command: a bad request raises even with no row, who same-request?"
  'same-request?
  (raised-who (lambda () (request-command #f (list node-a 'put #f #f #f)))))

;;; The mark (slice 11): its verdict, and the lookup's verdict with it

(define m1 #x1234567890abcdef)
(define m2 #x0fedcba987654321)

(test-equal "mark-verdict: no mark sent is absent; the file's own is same; any other is other"
  '(absent same other other)
  (attempt (lambda () (list (mark-verdict #f m1) (mark-verdict m1 m1) (mark-verdict m2 m1)
                            (mark-verdict 1 (- (expt 2 63) 1))))))

(test-equal "mark-verdict: what is no mark raises, who mark-verdict, with no irritant: a sent 0, string or 'invalid; a file's #f, 0 or string"
  (make-list 6 (list 'mark-verdict "a sent mark is #f or a mark, and the file's is a mark" '()))
  (map (lambda (args) (raised-as (lambda () (apply mark-verdict args))))
       (list (list 0 m1) (list "1234567890abcdef" m1) (list 'invalid m1)
             (list m1 #f) (list m1 0) (list #f "1234567890abcdef"))))

(test-equal "mark-command: a write with no ID, judged as an ID no row holds: absent and same apply, other is refuse-restored"
  '(apply apply refuse-restored)
  (attempt (lambda () (map mark-command '(absent same other)))))

(test-equal "mark-command: is request-step's command for unused and the verdict's event; the state stays unused"
  '(((unused apply) (unused apply) (unused refuse-restored)) (apply apply refuse-restored))
  (attempt (lambda ()
             (list (map (lambda (e) (call-with-values (lambda () (request-step 'unused e)) list))
                        '(mark-absent mark-same mark-other))
                   (map mark-command '(absent same other))))))

(test-equal "mark-command: what is no verdict raises, who mark-command, with no irritant"
  (make-list 3 (list 'mark-command "not a mark's verdict" '()))
  (map (lambda (v) (raised-as (lambda () (mark-command v)))) (list 'mark-other #f "same")))

;; Every request-ID verdict with every mark verdict: no ID (mark-command),
;; an ID no row holds, the row this request made, another request's row.
;; The ID is judged first: a replay and refuse-reused stand whatever the
;; mark; only an ID no row holds, or none, is judged by the mark.
(define put-req (list node-a 'put 7 #f #f))
(define its-row (list node-a "update" 8 #f #f))
(define another-row (list node-a "update" 9 #f #f))

(test-equal "command x mark: every combination, by ID verdict (none, unused, same, other) and mark verdict (absent, same, other)"
  '((none (apply apply refuse-restored))
    (unused (apply apply refuse-restored))
    (same (replay replay replay))
    (other (refuse-reused refuse-reused refuse-reused)))
  (attempt (lambda ()
             (let ((verdicts '(absent same other)))
               (list (list 'none (map mark-command verdicts))
                     (list 'unused (map (lambda (v) (request-command #f put-req v)) verdicts))
                     (list 'same (map (lambda (v) (request-command its-row put-req v)) verdicts))
                     (list 'other (map (lambda (v) (request-command another-row put-req v)) verdicts)))))))

(test-equal "command x mark: a replay wins over another mark; request_id_reused wins over another mark"
  '(replay refuse-reused)
  (attempt (lambda () (list (request-command its-row put-req 'other) (request-command another-row put-req 'other)))))

(test-equal "command x mark: another mark with an ID no row holds, or with no ID, is refuse-restored"
  '(refuse-restored refuse-restored)
  (attempt (lambda () (list (request-command #f put-req 'other) (mark-command 'other)))))

(test-equal "command x mark: absent and same are slice 10's answers exactly, the two-argument form's, for every row"
  '(#t #t)
  (attempt (lambda ()
             (let ((rows (list #f its-row another-row)))
               (list (equal? (map (lambda (r) (request-command r put-req 'absent)) rows)
                             (map (lambda (r) (request-command r put-req)) rows))
                     (equal? (map (lambda (r) (request-command r put-req 'same)) rows)
                             (map (lambda (r) (request-command r put-req)) rows)))))))

(test-equal "command x mark: a link's replay after its source moved on, sent with another mark, is still a replay"
  'replay
  (attempt (lambda ()
             (request-command (list node-a "link" 2 "related" target-p)
                              (list node-a 'link #f "related" target-p) 'other))))

(test-equal "command x mark: what is no verdict raises, who mark-command, even with a row (the request is judged first)"
  '(mark-command mark-command same-request?)
  (list (raised-who (lambda () (request-command #f put-req 'stale)))
        (raised-who (lambda () (request-command its-row put-req 'stale)))
        (raised-who (lambda () (request-command #f (list node-a 'put #f #f #f) 'other)))))

;;; The diagram, held to its file

(test-equal ".plans/machines/request.md is what the table renders"
  (attempt (lambda () (request-document)))
  (read-file ".plans/machines/request.md"))

(test-equal "the request document shows the diagram, the cells, the reasons and the ops"
  '(#t #t #t #t #t #t #t #t)
  (let ((doc (attempt (lambda () (request-document)))))
    (map (lambda (needle) (and (string? doc) (string-index-of doc needle) #t))
         (list "Generated from the table in `src/techo/request-id.sls`. Do not edit.\n"
               "stateDiagram-v2\n"
               "    unused --> used: changed\n"
               "    used --> used: same, other\n"
               "| unused | apply | apply | refuse-restored | -> used, stamp | nothing | cannot happen | cannot happen |\n"
               "| used | cannot happen | cannot happen | cannot happen | cannot happen | cannot happen | replay | refuse-reused |\n"
               "| used | mark-other | a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends |\n"
               "| put | `If-Match: n` | `update` | n + 1 |\n"))))

(test-end "request-id")

(exit (suite-exit-status runner))
