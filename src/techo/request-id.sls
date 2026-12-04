#!r6rs
;;; (techo request-id): slice 10's pure core. A write's Techo-Request-Id
;;; header, read and written; the request machine, a table over an ID's
;;; two states, and its pure step (ADR-0007); what the lookup's verdict is
;;; before the work, and the event a work's change rows name after it; the
;;; op a route's change row holds; and same-request?, whether a change row
;;; holding the ID is the change this request would have made; and slice
;;; 11's Techo-Mark on a write, judged by the same table after the ID.
;;; Pure: no database, no circuit, no clock.
;;;
;;; An ID's life, in one account: unused until a request that carries it
;;; makes a change, then used for ever. The table has no end, on purpose:
;;; no change row is deleted (ADR-0004), so an ID outlives its node. The
;;; shell looks the ID up among the account's change rows before the node
;;; is read (so before the 412, the 404 and every 409): none found, the ID
;;; is unused, the work runs, and request-made names the event by the
;;; change rows it made; found, the ID is used, and same-request? names the
;;; event: same or other. request-command does the looking-up half: apply,
;;; replay or refuse-reused.
;;;
;;; Slice 11: a write may carry the mark of the file it read its revision
;;; in. mark-verdict names it against the file's: absent, same or other.
;;; It is asked only of an ID no row holds, and of a write with no ID
;;; (mark-command), so after the ID and before the node: a copy of a write
;;; that landed is replayed, and an ID on another change refused, whatever
;;; mark it sends; another mark with an unused ID, or none, is
;;; refuse-restored, the 412 restored, and the work never runs.
;;;
;;; A change row and a request are plain lists, so they reach a job as
;;; plain data (ADR-0013):
;;;   ChangeRow = (List Bytevector String Natural (U String #f) (U Bytevector #f))
;;;               node, op, revision, a link's type and target (#f, #f for
;;;               a node's own change), as insert-change! writes them
;;;   Request   = (List Bytevector Symbol (U 'create Natural #f) (U String #f)
;;;                     (U Bytevector #f))
;;;               the node its path names (a link's source), the route's
;;;               operation (one of request-operations), its precondition
;;;               ('create, the If-Match revision, or #f for a link, which
;;;               takes none), and a link's type and target
;;;
;;; Nothing here raises with a request's text: the parser never raises, and
;;; every other raise is an assertion violation with no irritant, but
;;; machine-step's, whose irritants are the state and the event.
(library (techo request-id)
  (export parse-request-id request-id->string
          request-states request-events request-rows request-cant-happen request-step
          request-made request-command request-document
          request-operations request-op same-request? mark-verdict mark-command)
  (import (rnrs)
          (techo machine)
          (only (techo nodes) event-op lifecycle-events link-events)
          (only (techo tasks) task-events))

  ;;; The header

  ;; ows? : Char -> Boolean     HTTP's optional white space: a space or a tab
  (define (ows? c) (or (char=? c #\space) (char=? c #\tab)))

  ;; trim : String -> String     S without the spaces and tabs at either end,
  ;; as (techo nodes)' precondition trims a field
  (define (trim s)
    (let* ((n (string-length s))
           (start (let loop ((i 0))
                    (if (and (< i n) (ows? (string-ref s i))) (loop (+ i 1)) i)))
           (end (let loop ((j n))
                  (if (and (> j start) (ows? (string-ref s (- j 1)))) (loop (- j 1)) j))))
      (substring s start end)))

  ;; hex-value : Char -> (U Natural #f)     0 to 15 for 0-9 and a-f; #f else
  (define (hex-value c)
    (cond ((and (char<=? #\0 c) (char<=? c #\9)) (- (char->integer c) 48))
          ((and (char<=? #\a c) (char<=? c #\f)) (+ 10 (- (char->integer c) 97)))
          (else #f)))

  ;; The dashes' places in 8-4-4-4-12.
  (define dash-places '(8 13 18 23))

  ;; uuid-bytes : String -> (U Bytevector #f)
  ;; The 16 bytes of a string of exactly 36 characters, dashes at the four
  ;; places and lower-case hex digits elsewhere; #f for anything else.
  (define (uuid-bytes s)
    (and (= (string-length s) 36)
         (let ((bv (make-bytevector 16 0)))
           (let loop ((i 0) (k 0) (high #f))
             (cond ((= i 36) bv)
                   ((memv i dash-places)
                    (and (char=? (string-ref s i) #\-) (loop (+ i 1) k high)))
                   (else
                    (let ((v (hex-value (string-ref s i))))
                      (and v
                           (if high
                               (begin (bytevector-u8-set! bv k (+ (* high 16) v))
                                      (loop (+ i 1) (+ k 1) #f))
                               (loop (+ i 1) k v))))))))))

  ;; parse-request-id : (Listof String) -> (U Bytevector #f 'invalid)
  ;; Every Techo-Request-Id field value, as circuit's req-header-values
  ;; gives them: each field whole. None is #f: the write carries no ID. One
  ;; value whose text, its spaces and tabs at either end trimmed, is 36
  ;; characters of the shape 8-4-4-4-12 in lower-case hex, of any version
  ;; and any variant (K4), is its 16 bytes, fresh. Anything else is
  ;; 'invalid: the header twice (even with one value), a list of two in one
  ;; field, upper case, braces, a urn, no dashes, any other character or
  ;; white space, what is no list of strings. Never raises.
  (define (parse-request-id values)
    (cond ((null? values) #f)
          ((and (pair? values) (null? (cdr values)) (string? (car values)))
           (or (uuid-bytes (trim (car values))) 'invalid))
          (else 'invalid)))

  (define hex-digits "0123456789abcdef")

  ;; request-id->string : Bytevector -> String
  ;; An ID's text: 36 characters, 8-4-4-4-12, lower-case hex (traps.md:
  ;; number->string writes capitals, so it is not used). parse-request-id
  ;; reads it back. An assertion violation, with no irritant, for what is
  ;; no 16-byte bytevector.
  (define (request-id->string bv)
    (unless (and (bytevector? bv) (= (bytevector-length bv) 16))
      (assertion-violation 'request-id->string "a request ID is 16 bytes"))
    (let loop ((k 0) (acc '()))
      (if (= k 16)
          (list->string (reverse acc))
          (let* ((b (bytevector-u8-ref bv k))
                 (acc (if (memv k '(4 6 8 10)) (cons #\- acc) acc)))
            (loop (+ k 1)
                  (cons (string-ref hex-digits (mod b 16))
                        (cons (string-ref hex-digits (div b 16)) acc)))))))

  ;;; The request machine (the plan's "The machines")

  (define (same d e) d)

  ;; request-states : (Listof Symbol)
  ;; unused, the start; used. No end.
  (define request-states '(unused used))

  ;; request-events : (Listof Symbol)
  ;; mark-absent, mark-same and mark-other, the mark's verdict on a write
  ;; whose ID no row holds, or that carries none (slice 11: mark-command
  ;; names them, before the work); changed and unchanged, what a work with
  ;; an unused ID did (request-made names them); same and other, what the
  ;; lookup found for a used one (same-request? names them).
  (define request-events '(mark-absent mark-same mark-other changed unchanged same other))

  ;; request-rows : (Listof Row)
  ;; The seven rows, by state and then by event, as the plans' tables read.
  ;; Row is (state event next command update), as (techo machine) takes it.
  ;; apply runs the work; refuse-restored is the 412 restored (slice 11),
  ;; nothing written and no ID kept; stamp puts the ID on the one change
  ;; row the work made, in the same transaction; nothing keeps no trace
  ;; (rule 3: a refusal and a change of nothing are not remembered); replay
  ;; changes nothing and answers the feed's item for the ID's change;
  ;; refuse-reused is the 409 request_id_reused. Only stamp moves the
  ;; state.
  (define request-rows
    (list
     (list 'unused 'mark-absent 'unused 'apply same)
     (list 'unused 'mark-same 'unused 'apply same)
     (list 'unused 'mark-other 'unused 'refuse-restored same)
     (list 'unused 'changed 'used 'stamp same)
     (list 'unused 'unchanged 'unused 'nothing same)
     (list 'used 'same 'used 'replay same)
     (list 'used 'other 'used 'refuse-reused same)))

  ;; request-cant-happen : (Listof (List Symbol Symbol String))
  ;; The seven cells with no row, each with its reason.
  (define request-cant-happen
    '((unused same "an unused ID is on no change row, so the lookup finds none to judge")
      (unused other "an unused ID is on no change row, so the lookup finds none to judge")
      (used mark-absent "a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends")
      (used mark-same "a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends")
      (used mark-other "a used ID is judged by its change row, never by the mark: a replay, or request_id_reused, whatever mark it sends")
      (used changed "a used ID is found before the node is read, so the work never runs")
      (used unchanged "a used ID is found before the node is read, so the work never runs")))

  (define request-machine (make-machine request-rows))

  ;; request-step : Symbol Symbol -> (values Symbol Symbol)
  ;; The state and the event to the next state and the command: apply,
  ;; refuse-restored, stamp, nothing, replay or refuse-reused. An assertion
  ;; violation, who 'machine-step, its irritants the state and the event,
  ;; for a pair with no row: the seven cells that cannot happen, and what
  ;; is no state or event of the table.
  (define (request-step state event)
    (let-values (((next command)
                  (machine-step request-machine (cons state #f) (cons event #f))))
      (values (car next) (car command))))

  ;; request-made : Natural -> Symbol
  ;; The event a work with an unused ID names by the change rows it made:
  ;; 0 is unchanged, 1 is changed. More is an assertion violation, with no
  ;; irritant: a route that takes the header makes at most one change row,
  ;; on the node its path names (the review's P7). So is what is no exact
  ;; natural number.
  (define (request-made n)
    (case n
      ((0) 'unchanged)
      ((1) 'changed)
      (else (assertion-violation 'request-made
                                 "a route that takes the header makes at most one change row"))))

  ;;; The op a route's change row holds

  ;; request-operations : (Listof Symbol)
  ;; The operations of the thirteen routes that take the header, by the
  ;; event each sends: PUT /v1/nodes/{id} (put: a create or a replace), its
  ;; DELETE (purge), archive, unarchive, trash, untrash, done, wontdo,
  ;; reopen, move, revisions/{n}/restore (restore), and a link's PUT (link)
  ;; and DELETE (unlink). move-children and the tags' rename and removal
  ;; refuse the header (J2), and are not here.
  (define request-operations
    '(put purge archive unarchive trash untrash done wontdo reopen move restore link unlink))

  (define (revision? x) (and (integer? x) (exact? x) (>= x 1)))

  ;; pre-ok? : Symbol Any -> Boolean
  ;; Whether PRE is a precondition OPERATION's route takes: a put's is
  ;; 'create or a revision; a link's and an unlink's is #f, as a link takes
  ;; none (ADR-0004, amended 2026-11-26); every other's a revision.
  (define (pre-ok? operation pre)
    (case operation
      ((put) (or (eq? pre 'create) (revision? pre)))
      ((link unlink) (not pre))
      (else (revision? pre))))

  ;; request-op : Symbol (U 'create Natural #f) -> String
  ;; The op the store writes on the change row of OPERATION's route with
  ;; precondition PRE, as its call sites name it: a put with 'create
  ;; "create" (insert-node!), with a revision "update" (put-work); restore
  ;; "restore" (restore-work); done, wontdo and reopen their names
  ;; (task-work's symbol->string); a lifecycle event, move, link and
  ;; unlink event-op's (lifecycle-work, move-node!, insert-link!,
  ;; delete-link!). An assertion violation, who 'request-op, with no
  ;; irritant, for an operation not of request-operations, or a
  ;; precondition its route never has.
  (define (request-op operation pre)
    (unless (and (symbol? operation) (memq operation request-operations))
      (assertion-violation 'request-op "not a route that takes the header"))
    (unless (pre-ok? operation pre)
      (assertion-violation 'request-op "not a precondition this route takes"))
    (cond ((eq? operation 'put) (if (eq? pre 'create) "create" "update"))
          ((eq? operation 'restore) "restore")
          ((memq operation task-events) (symbol->string operation))
          ((or (memq operation lifecycle-events) (eq? operation 'move) (memq operation link-events))
           (event-op operation))
          (else (assertion-violation 'request-op "not a route that takes the header"))))

  ;;; same-request? (the plan's "What the server does with it", the review's P7)

  (define (id? x) (and (bytevector? x) (= (bytevector-length x) 16)))

  ;; request-ok? : Any -> Boolean     a Request, its precondition its route's,
  ;; a type and target exactly for a link's two operations
  (define (request-ok? req)
    (and (list? req) (= (length req) 5)
         (id? (car req))
         (symbol? (cadr req)) (memq (cadr req) request-operations)
         (pre-ok? (cadr req) (caddr req))
         (if (memq (cadr req) link-events)
             (and (string? (list-ref req 3)) (id? (list-ref req 4)))
             (and (not (list-ref req 3)) (not (list-ref req 4))))))

  ;; row-ok? : Any -> Boolean     a ChangeRow
  (define (row-ok? row)
    (and (list? row) (= (length row) 5)
         (id? (car row))
         (string? (cadr row))
         (revision? (caddr row))
         (or (not (list-ref row 3)) (string? (list-ref row 3)))
         (or (not (list-ref row 4)) (id? (list-ref row 4)))))

  ;; same-request? : ChangeRow Request -> Boolean
  ;; Whether ROW, the change row that holds the request's ID, is the change
  ;; this request would have made, judged on what the row holds:
  ;;   - the same node (a link's: its source);
  ;;   - the op request-op names for the request's operation and
  ;;     precondition;
  ;;   - for a node's own write, its revision: 1 for a create; the
  ;;     If-Match plus one for any other (insert-change!'s call sites);
  ;;   - for a link or an unlink, the same type and target, and no revision
  ;;     compared: a link has no precondition, and its row is at the
  ;;     source's revision as the job read it (P7).
  ;; Not judged: the body, a move's new parent, the revision a restore
  ;; copies (J3). An assertion violation, who 'same-request?, with no
  ;; irritant, for what is no ChangeRow or no Request.
  (define (same-request? row req)
    (unless (row-ok? row) (assertion-violation 'same-request? "not a change row"))
    (unless (request-ok? req) (assertion-violation 'same-request? "not a request"))
    (let ((operation (cadr req)) (pre (caddr req)))
      (and (bytevector=? (car row) (car req))
           (string=? (cadr row) (request-op operation pre))
           (if (memq operation link-events)
               (and (string=? (list-ref row 3) (list-ref req 3))
                    (bytevector=? (list-ref row 4) (list-ref req 4)))
               (= (caddr row) (if (eq? pre 'create) 1 (+ pre 1)))))))

  ;;; The mark (slice 11)

  (define (mark? x) (and (integer? x) (exact? x) (>= x 1)))

  ;; mark-verdict : (U Natural #f) Natural -> Symbol
  ;; The Techo-Mark a write sent, parse-mark's mark or #f for none, against
  ;; FILE, the file's restore mark read in the write's job: absent for
  ;; none, same for FILE, other for any other. An assertion violation, who
  ;; 'mark-verdict, with no irritant, for a SENT that is neither #f nor a
  ;; mark, or a FILE that is no mark.
  (define (mark-verdict sent file)
    (unless (and (or (not sent) (mark? sent)) (mark? file))
      (assertion-violation 'mark-verdict "a sent mark is #f or a mark, and the file's is a mark"))
    (cond ((not sent) 'absent)
          ((= sent file) 'same)
          (else 'other)))

  ;; mark-events : (Listof (Pair Symbol Symbol))     a verdict and its event
  (define mark-events '((absent . mark-absent) (same . mark-same) (other . mark-other)))

  ;; mark-event : Symbol -> Symbol
  ;; VERDICT's event of the table; an assertion violation, who
  ;; 'mark-command, with no irritant, for what is no verdict.
  (define (mark-event verdict)
    (let ((e (and (symbol? verdict) (assq verdict mark-events))))
      (unless e (assertion-violation 'mark-command "not a mark's verdict"))
      (cdr e)))

  ;; mark-command : Symbol -> Symbol
  ;; The verdict of a write whose ID no row holds, or that carries none (a
  ;; write with no ID is judged as one with an unused ID): request-step's
  ;; command for unused and VERDICT's event, before the work. absent and
  ;; same are apply; other is refuse-restored. An assertion violation, who
  ;; 'mark-command, with no irritant, for what is no verdict.
  (define (mark-command verdict)
    (let-values (((next command) (request-step 'unused (mark-event verdict))))
      command))

  ;; request-command : (U ChangeRow #f) Request [Symbol] -> Symbol
  ;; The lookup's verdict, before the node is read: ROW is the account's
  ;; change row that holds the request's ID, or #f for none; VERDICT is
  ;; mark-verdict's, absent when not given (slice 10's two arguments). None
  ;; is mark-command's: the ID is unused, and the work runs unless the mark
  ;; is another's (refuse-restored). A row is request-step's command for
  ;; used and same-request?'s event, the mark not asked: replay or
  ;; refuse-reused. The request is judged first, even with no row: an
  ;; assertion violation, who 'same-request?, for what is no Request or no
  ;; ChangeRow; then the verdict, even with a row: who 'mark-command for
  ;; what is no verdict.
  (define request-command
    (case-lambda
      ((row req) (request-command row req 'absent))
      ((row req verdict)
       (unless (request-ok? req) (assertion-violation 'same-request? "not a request"))
       (mark-event verdict)
       (if (not row)
           (mark-command verdict)
           (let-values (((next command)
                         (request-step 'used (if (same-request? row req) 'same 'other))))
             command)))))

  ;;; The document

  ;; table-line : (Listof String) -> String     "| a | b |" and a newline
  (define (table-line cells)
    (string-append "| " (fold-left (lambda (acc c) (string-append acc " | " c))
                                  (car cells) (cdr cells))
                   " |\n"))

  ;; rule-line : (Listof Any) -> String     "|---|---|" for two columns
  (define (rule-line columns)
    (string-append (apply string-append (map (lambda (c) "|---") columns)) "|\n"))

  ;; cell : Symbol Symbol -> String
  ;; The row's command, with "-> next, " before it when the state moves;
  ;; "cannot happen"; or "no row", which no test passes.
  (define (cell s e)
    (cond ((find (lambda (r) (and (eq? (car r) s) (eq? (cadr r) e))) request-rows)
           => (lambda (r)
                (if (eq? (caddr r) s)
                    (symbol->string (cadddr r))
                    (string-append "-> " (symbol->string (caddr r)) ", "
                                   (symbol->string (cadddr r))))))
          ((find (lambda (c) (and (eq? (car c) s) (eq? (cadr c) e))) request-cant-happen)
           "cannot happen")
          (else "no row")))

  ;; op-line : Symbol (U 'create 'n #f) -> String
  ;; One line of the ops' table: the operation, its precondition, the op
  ;; request-op names (asked of 7 for n) and the row's revision.
  (define (op-line operation pre)
    (let ((op (request-op operation (if (eq? pre 'n) 7 pre))))
      (table-line (list (symbol->string operation)
                        (case pre ((create) "`If-None-Match: *`") ((n) "`If-Match: n`") (else "none"))
                        (string-append "`" op "`")
                        (case pre ((create) "1") ((n) "n + 1") (else "not compared"))))))

  ;; request-document : -> String
  ;; The text of .plans/machines/request.md, rendered from the table and
  ;; request-op: the diagram, each cell's command, why each cell that
  ;; cannot happen can't, and the op and revision each route's row holds.
  (define (request-document)
    (string-append
     "# The request machine\n\n"
     "Generated from the table in `src/techo/request-id.sls`. Do not edit.\n"
     "Regenerate with `scripts/guix-env make machines`; "
     "a test fails when this file differs.\n\n"
     "A request ID's life, in one account. It starts `unused` and has no end, on\n"
     "purpose: no change row is deleted, so an ID is kept for ever and outlives its\n"
     "node.\n\n"
     "A write that carries an ID asks this table first, in its own job, after the\n"
     "key and before the node is read: so before the 412, the 404 and every 409.\n"
     "`request-command` looks the ID up among the account's change rows. None found,\n"
     "the ID is `unused`, and the mark the write sent is judged (slice 11):\n"
     "`mark-absent` for none, `mark-same` for the file's own, `mark-other` for any\n"
     "other. A write with no ID is judged the same way, by `mark-command`, as one\n"
     "whose ID is unused. `apply` runs the write's work, and `request-made` names\n"
     "the event by the change rows the work made, `changed` for one and `unchanged`\n"
     "for none.\n"
     "More is an assertion violation: a route that takes the header makes at most\n"
     "one change row, on the node its path names. Found, the ID is `used`, and\n"
     "`same-request?` names the event: `same` when the row is the change this\n"
     "request would have made, else `other`.\n\n"
     "`stamp` puts the ID on the work's one change row, in the same transaction.\n"
     "`nothing` keeps no trace: a refusal, and a link's `PUT` that found the link\n"
     "there, are not remembered. `refuse-restored` is the 412 `restored`: the write\n"
     "believes in another history of the file, so nothing is written and no ID is\n"
     "kept. `replay` changes nothing and answers the feed's item for the ID's\n"
     "change. `refuse-reused` is the 409 `request_id_reused`. A used ID is never\n"
     "judged by its mark: a copy of a write that landed is replayed whatever mark\n"
     "it sends.\n"
     "The node's, the Task's and the link's tables are asked only after `apply`.\n\n"
     "```mermaid\n"
     (machine->mermaid request-machine)
     "```\n\n"
     "## The command each cell names\n\n"
     (table-line (cons "State" (map symbol->string request-events)))
     (rule-line (cons 'state request-events))
     (apply string-append
            (map (lambda (s) (table-line (cons (symbol->string s)
                                               (map (lambda (e) (cell s e)) request-events))))
                 request-states))
     "\n## Why a cell cannot happen\n\n"
     (table-line '("State" "On" "Why"))
     (rule-line '(state on why))
     (apply string-append
            (map (lambda (c) (table-line (list (symbol->string (car c))
                                               (symbol->string (cadr c))
                                               (caddr c))))
                 request-cant-happen))
     "\n## The same request\n\n"
     "`same-request?` judges the row that holds the ID on what it holds: the same\n"
     "node (a link's source), the op below, and the revision below. A link's type\n"
     "and target must be the same too, and its revision is not compared: a link has\n"
     "no precondition, and its row is at the source's revision as the job read it.\n"
     "Not judged: the body, a move's new parent, the revision a restore copies.\n\n"
     (table-line '("Operation" "Precondition" "Op" "The row's revision"))
     (rule-line '(operation precondition op revision))
     (op-line 'put 'create)
     (apply string-append
            (map (lambda (operation)
                   (op-line operation (if (memq operation link-events) #f 'n)))
                 request-operations))))
)
