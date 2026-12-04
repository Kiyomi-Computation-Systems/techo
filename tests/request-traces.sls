#!r6rs
;;; (request-traces): the request model's traces, named and to a depth, as
;;; JSON values for the client's session and a later replay layer.
;;; scripts/request-traces.sps prints them, one file at a time, and `make
;;; request-traces` writes them into build/request-traces/.
;;; tests/test-request-model.sps holds the named traces: each is the
;;; explorer's shortest, or a sequence that must still lead where it is
;;; held to lead, and their export reads back as the same labels. Test-only:
;;; it lives in tests/. Pure: it builds values; it writes nothing.
;;;
;;; Slice 11 adds the restore runs (restore-traces, restore-depth-runs):
;;; one restore, and the client's marks. Their files are new, and only they
;;; show a mark (mark-files): every file of slice 10 is as it was, byte for
;;; byte. tests/test-request-mark.sps holds their named traces, and
;;; tests/test-request-replay.sps replays them on the real routes.
;;;
;;; The format is the script's header's.
(library (request-traces)
  (export named-traces named-name named-file named-kind named-scenario named-settings
          named-expect named-trace named-config
          restore-props restore-traces restore-depth-runs mark-files
          depth-runs export-names export-file trace-steps steps->labels)
  (import (rnrs)
          (explore)
          (request-client)
          (request-model))

  ;;; The named traces: (name file kind scenario settings expect trace)
  ;;;   kind     shortest: the explorer's shortest violation, held; given:
  ;;;            a sequence held for what it shows, replayed only
  ;;;   expect   the properties broken at the trace's end: the invariant's,
  ;;;            and final where no step is left and the final check fails

  ;; named-name, named-file, named-kind, named-scenario, named-settings,
  ;; named-expect, named-trace : Named -> the field
  (define (named-name n) (list-ref n 0))
  (define (named-file n) (list-ref n 1))
  (define (named-kind n) (list-ref n 2))
  (define (named-scenario n) (list-ref n 3))
  (define (named-settings n) (list-ref n 4))
  (define (named-expect n) (list-ref n 5))
  (define (named-trace n) (list-ref n 6))

  ;; named-config : Named -> Config
  (define (named-config n) (model-config (scenario-of-name (named-scenario n)) (named-settings n)))

  (define (named name file kind scenario settings expect trace)
    (list name file kind scenario settings expect trace))

  ;; named-traces : (Listof Named)
  (define named-traces
    (list
     ;; Rule 9 and L2, and the behaviour before them
     (named "L1: before rule 9, a merge carries a given-up create that landed" "rule-9" 'given
            "create" '((flags . (give-up no-rule-9))) '(S3)
            '((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t))
              (peer untrash P) (send x1) (arrive x1) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (merge x2 x3) (send x3) (arrive x3)))
     (named "no rule 9: the shortest" "rule-9" 'shortest
            "create" '((flags . (give-up no-rule-9))) '(S3)
            '((send x1) (arrive x1) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (merge x2 x3) (send x3) (arrive x3)))
     (named "rule 9 with the lookup first and the 412 after: the shortest" "rule-9" 'shortest
            "create" '((flags . (give-up lookup-first))) '(S2 S4)
            '((send x1) (give-up x1 x2) (send x2) (ask x1 (unknown unknown_request)) (arrive x1) (arrive x2)
              (deliver x2 (refused precondition_failed #t))))
     (named "C1: a given-up create of a node the peer made and purged ends never" "rule-9" 'given
            "create-purged" '((flags . (give-up))) '()
            '((send x1) (drop x1) (give-up x1 x2) (peer create A #f) (peer trash A) (peer purge A)
              (send x2) (arrive x2) (deliver x2 (refused precondition_failed #t)) (read A)
              (ask x1 (unknown unknown_request))))
     (named "no rule 9, on a move: the shortest" "rule-9" 'shortest
            "move" '((flags . (give-up no-rule-9))) '(S3)
            '((send x1) (arrive x1) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (merge x2 x3) (send x3) (arrive x3)))
     (named "C2 before rule 9: a move refused for another node's sake, given up for another parent, lands late" "rule-9" 'given
            "move" '((flags . (give-up no-rule-9))) '(S3)
            '((peer move P1 A) (send x1) (arrive x1) (deliver x1 (refused would_loop #t)) (peer move P1 #f)
              (send x1) (arrive x1) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (merge x2 x3) (send x3) (arrive x3)))
     (named "L2's variant, a node's 404 trusted without the echo: the shortest" "l2" 'shortest
            "replace" '((server . v2) (flags . (trust-404))) '(S5)
            '((peer trash A) (peer purge A) (send x1) (arrive x1) (deliver x1 (refused not_found #f))))
     (named "L2: before L2, a node's 404 without the echo taken as final" "l2" 'given
            "replace" '((server . v2) (flags . (trust-404))) '(S2 S5)
            '((send x1) (arrive x1) (peer trash A) (peer purge A) (send x1) (arrive x1)
              (deliver x1 (refused not_found #f))))
     ;; The plan's variants
     (named "V1: the lookup after the precondition" "v1" 'shortest
            "replace" '((server . v1)) '(S2)
            '((send x1) (arrive x1) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "V1, on a create, S4 alone" "v1" 'shortest
            "create" '((server . v1) (properties . (S4))) '(S4)
            '((send x1) (arrive x1) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "V2: a server before this slice, a client that trusts a 412 without the echo: S2" "v2" 'shortest
            "replace" '((server . v2) (flags . (trust-412)) (properties . (S2))) '(S2)
            '((send x1) (arrive x1) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f))))
     (named "V2, S3" "v2" 'shortest
            "replace" '((server . v2) (flags . (trust-412)) (properties . (S3))) '(S3)
            '((send x1) (arrive x1) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f))
              (merge x1 x2) (send x2) (arrive x2)))
     (named "V2, S5" "v2" 'shortest
            "replace" '((server . v2) (flags . (trust-412)) (properties . (S5))) '(S5)
            '((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f))))
     (named "V3: the echo only where an ID was kept, the reference client" "v3" 'shortest
            "replace" '((server . v3)) '(final)
            '((peer write A) (peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f))))
     (named "V3, K3's caveat client" "v3" 'shortest
            "replace" '((server . v3) (flags . (trust-after-echo give-up))) '(S5)
            '((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #f)) (give-up x1)
              (ask x1 (unknown unknown_request))))
     (named "V4: a refusal remembered" "v4" 'shortest
            "create" '((server . v4)) '(final)
            '((peer trash P) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t)) (peer untrash P)
              (send x1) (arrive x1) (deliver x1 (refused invalid_parent #t))))
     (named "V4, the user free to give up once: the successor is kept, and never applies" "v4" 'shortest
            "create" '((server . v4) (flags . (give-up)) (copies . 1)) '(final)
            '((peer trash P) (give-up x1 x2) (send x2) (arrive x2) (deliver x2 (refused invalid_parent #t))
              (peer untrash P) (send x2) (arrive x2) (deliver x2 (refused invalid_parent #t))
              (ask x1 (unknown unknown_request))))
     (named "V6: the stamp on no row" "v6" 'shortest
            "replace" '((server . v6-none)) '(S2)
            '((send x1) (arrive x1) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "V6: the stamp on the row before" "v6" 'shortest
            "replace" '((server . v6-wrong)) '(S1)
            '((send x1) (arrive x1)))
     (named "V7: a link's revision compared" "v7" 'shortest
            "link" '((server . v7)) '(R1)
            '((send x1) (arrive x1) (peer write A) (send x1) (arrive x1)))
     ;; This suite's own
     (named "own: a 409 taken as final" "own" 'shortest
            "create" '((flags . (final-409))) '(S2 S4)
            '((peer trash P) (send x1) (arrive x1) (peer untrash P) (send x1) (arrive x1)
              (deliver x1 (refused invalid_parent #t))))
     (named "own: a link's 404 taken as final" "own" 'shortest
            "link" '((flags . (final-link-404))) '(S2)
            '((send x1) (arrive x1) (deliver x1 (applied #f #t)) (peer unlink A "related" P) (next x2)
              (send x2) (arrive x2) (peer link A "related" P) (send x2) (arrive x2)
              (deliver x2 (refused not_found #t))))
     ;; The limits
     (named "limit, rule 3: a late copy of a link's request resolved kept changes the link" "limits" 'shortest
            "link" '((properties . (S2k))) '(S2k)
            '((peer link A "related" P) (send x1) (arrive x1) (peer unlink A "related" P) (send x1) (arrive x1)
              (deliver x1 (kept #f #t))))
     (named "limit, rule 7: a restore from a backup undoes a final belief" "limits" 'shortest
            "replace" '((restores . 1)) '(S2)
            '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (restore)))
     ;; The upgrade: a server before this slice, then the new build on the
     ;; same data. First the client before the covered rule (the flaw)
     (named "upgrade, before the covered rule: x1 lands on the old build with no ID, and its copy after the upgrade is an echoed 412: the shortest" "upgrade" 'shortest
            "replace" '((mode . old) (upgrades . 1) (flags . (no-covered-rule))) '(S2)
            '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "upgrade, before the covered rule, on a create: the client takes its own node for another's: the shortest" "upgrade" 'shortest
            "create" '((mode . old) (upgrades . 1) (flags . (no-covered-rule))) '(S2 S4)
            '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "upgrade, before the covered rule, on a move: the shortest" "upgrade" 'shortest
            "move" '((mode . old) (upgrades . 1) (flags . (no-covered-rule))) '(S2)
            '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))))
     (named "upgrade, before the covered rule: the merge from the wrong base, S3 alone: the shortest" "upgrade" 'shortest
            "replace" '((mode . old) (upgrades . 1) (flags . (no-covered-rule)) (properties . (S3))) '(S3)
            '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t))
              (merge x1 x2) (send x2) (arrive x2)))
     (named "upgrade, before the covered rule: a create given up, its successor's 412, and the lookup's unknown_request taken as final" "upgrade" 'given
            "create" '((mode . old) (upgrades . 1) (flags . (no-covered-rule give-up)) (copies . 1)) '(S2 S4)
            '((send x1) (arrive x1) (lose x1 (applied 1 #f)) (upgrade) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (ask x1 (unknown unknown_request))))
     (named "upgrade, before the covered rule: a replace given up, and rule 9 settles it never on the head and the lookup" "upgrade" 'given
            "replace" '((mode . old) (upgrades . 1) (flags . (no-covered-rule give-up)) (copies . 1)) '(S2)
            '((send x1) (arrive x1) (lose x1 (applied 2 #f)) (upgrade) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (read A) (ask x1 (unknown unknown_request))))
     (named "upgrade, before the covered rule: a copy refused by the old build, the other landing after the upgrade, is stamped: nothing breaks" "upgrade" 'given
            "create" '((mode . old) (upgrades . 1) (flags . (no-covered-rule))) '()
            '((peer trash P) (send x1) (send x1) (arrive x1) (deliver x1 (refused invalid_parent #f)) (upgrade)
              (peer untrash P) (arrive x1) (deliver x1 (applied 1 #t))))
     ;; The covered rule
     (named "the covered rule: x1 landed on the old build; its echoed 412 after the upgrade is not final, and x1 ends in review" "upgrade" 'given
            "replace" '((mode . old) (upgrades . 1) (peer . 0)) '()
            '((send x1) (arrive x1) (lose x1 (applied 2 #f)) (upgrade) (send x1) (arrive x1)
              (deliver x1 (refused precondition_failed #t))))
     (named "the covered rule: the probe's unknown_request on the new build before the first send, and x1's echoed 412 is final" "upgrade" 'given
            "replace" '((mode . old) (upgrades . 1)) '()
            '((upgrade) (probe (unknown unknown_request)) (peer write A) (send x1) (arrive x1)
              (deliver x1 (refused precondition_failed #t))))
     (named "the covered rule: x1, sent to the old build, given up for x2 sent once the flag is set: x2's 412 is final, x1's lookup is not, and the merge waits" "upgrade" 'given
            "replace" '((mode . old) (upgrades . 1) (flags . (give-up)) (copies . 1) (peer . 0)) '()
            '((send x1) (arrive x1) (lose x1 (applied 2 #f)) (upgrade) (send x1) (arrive x1)
              (deliver x1 (refused precondition_failed #t)) (give-up x1 x2) (send x2) (arrive x2)
              (deliver x2 (refused precondition_failed #t)) (read A) (ask x1 (unknown unknown_request))))
     (named "the covered rule and C3: a parent's create in review holds its child back for ever: the shortest" "upgrade" 'shortest
            "two-nodes" '((mode . old) (upgrades . 1)) '(final)
            '((send x1) (arrive x1) (lose x1 (applied 1 #f)) (upgrade) (peer trash P) (peer untrash P) (send x1)
              (arrive x1) (deliver x1 (refused precondition_failed #t)) (next x2)))
     (named "limit, across the upgrade: a link the old build made is made again after it was removed (S1o)" "upgrade" 'given
            "link" '((mode . old) (upgrades . 1) (properties . (S1o))) '(S1o)
            '((send x1) (arrive x1) (upgrade) (peer unlink A "related" P) (send x1) (arrive x1)))
     (named "limit, rule 3 across the upgrade: a link the old build made, sent again, is kept: the shortest" "upgrade" 'shortest
            "link" '((mode . old) (upgrades . 1) (properties . (S2k))) '(S2k)
            '((send x1) (arrive x1) (upgrade) (send x1) (arrive x1) (deliver x1 (kept #f #t))))
     ;; A wrong client, which sends a used ID on another request
     (named "a wrong client: x1's ID sent again with another If-Match is refused request_id_reused" "reused" 'given
            "replace" '((flags . (reuse-id))) '(R1)
            '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (reuse x1 if-match) (arrive x1 if-match)))
     (named "a wrong client: x1's ID sent again on another node is refused request_id_reused" "reused" 'given
            "replace" '((flags . (reuse-id))) '(R1)
            '((send x1) (arrive x1) (deliver x1 (applied 2 #t)) (reuse x1 node) (arrive x1 node)))))

  ;; depth-runs : (Listof (List String String Settings Natural Natural))
  ;; For each scenario, the file, the scenario, its settings (the user free
  ;; to give one request up, two copies in flight), the depth and the most
  ;; traces taken, in breadth-first order: a depth that gives a few hundred,
  ;; every one of them.
  (define depth-runs
    '(("depth-replace" "replace" ((flags . (give-up))) 5 1000)
      ("depth-replace-twice" "replace-twice" ((flags . (give-up))) 5 1000)
      ("depth-create" "create" ((flags . (give-up))) 6 1000)
      ("depth-link" "link" ((flags . (give-up))) 5 1000)
      ("depth-move" "move" ((flags . (give-up))) 5 1000)
      ("depth-create-purged" "create-purged" ((flags . (give-up))) 6 1000)
      ("depth-two-nodes" "two-nodes" ((flags . (give-up))) 6 1000)
      ("depth-trash-purge" "trash-purge" ((flags . (give-up))) 6 1000)
      ("depth-create-replace" "create-replace" ((flags . (pipeline))) 6 1000)))

  ;;; The restore runs (slice 11): one restore, the client's marks

  ;; restore-props : (Listof Symbol)     what a run with a restore asks (tests/test-request-mark.sps's)
  (define restore-props '(S1 S2m S3 S4m S5 S6 S6k R1 R2))

  ;; restore-run : Settings -> Settings     one restore and restore-props, under MORE: a setting there wins
  (define (restore-run more) (append more (list '(restores . 1) (cons 'properties restore-props))))

  ;; before-s6 : Settings     the restore properties as they were before S6 and S6k
  (define before-s6 '((restores . 1) (properties . (S1 S2m S3 S4m S5 R1 R2))))

  ;; restore-traces : (Listof Named)
  ;; The plan's hole on the right server; each wrong client's shortest
  ;; trace, as tests/test-request-mark.sps finds it (any-mark, the plan's
  ;; first rules; landed-any-mark; kept-any-mark and its unlink's mirror;
  ;; one-mark; no-reread); and the no-mark limit. Each server is the right
  ;; one: tests/test-request-replay.sps replays every one on the real
  ;; routes, which must answer as the model's right server does.
  (define restore-traces
    (list
     (named "the hole: the plan's nine steps on the right server: x2, sent with the mark its base came with, is refused restored, nothing written" "restore-hole" 'given
            "replace" (restore-run '()) '()
            '((peer write A) (send x1) (arrive x1) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
              (restore) (peer write A) (send x2) (arrive x2)))
     (named "any-mark, the plan's first rules: x1's old copy's 412, made in m0, taken final after the sync sent x1 again with m1, and that copy lands: the shortest" "restore-clients" 'shortest
            "replace" (append before-s6 '((flags . (any-mark)))) '(S2m)
            '((peer write A) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
              (deliver x1 (refused restored #t m1)) (sync) (send x1) (arrive x1 m1)
              (deliver x1 (refused precondition_failed #t))))
     (named "landed-any-mark: x1's applied answer from m0 settles it after the sync sent it again with m1, whose copy is lost: the shortest" "restore-clients" 'shortest
            "replace" (restore-run '((flags . (landed-any-mark)))) '(S6)
            '((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
              (send x1) (deliver x1 (applied 2 #t)) (drop x1 m1)))
     (named "kept-any-mark: x1's link PUT answered kept by m0 settles it after the sync sent it again with m1, whose copy is lost: the shortest" "restore-clients" 'shortest
            "link" (restore-run '((flags . (kept-any-mark)))) '(S6k)
            '((peer link A "related" P) (send x1) (arrive x1) (restore) (send x1) (arrive x1)
              (deliver x1 (refused restored #t m1)) (sync) (send x1) (deliver x1 (kept #f #t)) (drop x1 m1)))
     (named "kept-any-mark, the unlink's mirror: x2's unlink answered 404 by m0 settles it kept after the sync sent it again with m1, whose copy is lost, while the peer made the link in m1" "restore-clients" 'given
            "link" (restore-run '((flags . (kept-any-mark)))) '(S6k)
            '((send x1) (arrive x1) (deliver x1 (applied #f #t)) (peer unlink A "related" P) (next x2) (send x2)
              (arrive x2) (restore) (peer link A "related" P) (send x2) (arrive x2)
              (deliver x2 (refused restored #t m1)) (sync) (send x2) (deliver x2 (refused not_found #t))
              (drop x2 m1)))
     (named "one-mark, one mark for the whole copy from any answer: an old answer's mark taken back, its landing from m0 settles x1, whose copy with m1 was lost: the shortest" "restore-clients" 'shortest
            "replace" (restore-run '((flags . (one-mark)))) '(S6)
            '((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (send x1)
              (deliver x1 (applied 2 #t)) (drop x1 m1)))
     (named "no-reread, the old revision sent with the new mark unread: an old answer's mark taken for the file's at its next sync, its landing from m0 settles x1, whose copy with m1 was lost: the shortest" "restore-clients" 'shortest
            "replace" (restore-run '((flags . (no-reread)))) '(S6)
            '((send x1) (arrive x1) (restore) (send x1) (arrive x1) (deliver x1 (refused restored #t m1)) (sync)
              (deliver x1 (applied 2 #t)) (send x1) (drop x1 m1) (sync)))
     (named "limit: a client that sends no mark (no-mark) still loses the write: the nine steps, x2 written blind: the shortest" "restore-limits" 'shortest
            "replace" (restore-run '((flags . (no-mark)) (properties . (S3)) (final . #f))) '(S3)
            '((peer write A) (send x1) (arrive x1 none) (deliver x1 (refused precondition_failed #t)) (merge x1 x2)
              (restore) (peer write A) (send x2) (arrive x2 none)))))

  ;; restore-depth-runs : (Listof (List String String Settings Natural Natural))
  ;; As depth-runs, with one restore and the restore properties, the
  ;; client keeping every request (with give-up the trees are too wide to
  ;; reach the sync): replace and create to depth 7 (566 and 236 traces),
  ;; link to depth 7 (1,064: at 6 N10's lookup between the sync and the
  ;; next copy left no copy sent with m1), every one of them. A restore is
  ;; in 330, 155 and 542 of them, a sync in 51, 17 and 62.
  ;; tests/test-request-replay.sps
  ;; replays every one with a restore on the real routes, a real restore
  ;; each: some 75 ms a trace, so a step deeper (1,448 of them) took the
  ;; suite past 260 s.
  (define restore-depth-runs
    (list (list "depth-restore-replace" "replace" (restore-run '()) 7 1000)
          (list "depth-restore-create" "create" (restore-run '()) 7 1000)
          (list "depth-restore-link" "link" (restore-run '()) 7 1100)))

  ;; mark-files : (Listof String)     the files that show the marks: the restore runs' alone
  (define mark-files
    (fold-left (lambda (acc n) (if (member n acc) acc (append acc (list n))))
               '()
               (append (map car restore-depth-runs) (map named-file restore-traces))))

  ;; export-names : (Listof String)
  ;; Every file's name, the depth runs' first, then the named traces',
  ;; each once, in order; then the restore runs' (mark-files).
  (define export-names
    (append (fold-left (lambda (acc n) (if (member n acc) acc (append acc (list n))))
                       '()
                       (append (map car depth-runs) (map named-file named-traces)))
            mark-files))

  ;;; JSON values: an object is an alist, an array a vector, null 'null

  (define (str x) (if x (symbol->string x) 'null))
  (define (vec xs f) (list->vector (map f xs)))

  ;; head-value : Head -> Object     (rev content state parent)
  (define (head-value h)
    (if h
        (list (cons "revision" (car h)) (cons "content" (vec (cadr h) symbol->string))
              (cons "state" (str (caddr h))) (cons "parent" (str (cadddr h))))
        'null))

  (define (request-value r)
    (let ((pre (request-pre r)) (l (request-link r)) (a (request-assumed r)))
      (list (cons "id" (str (request-id r)))
            (cons "op" (str (request-operation r)))
            (cons "node" (str (request-node r)))
            (cons "create" (eq? pre 'create))
            (cons "if_match" (if (number? pre) pre 'null))
            (cons "parent" (str (request-parent r)))
            (cons "link" (if l (list (cons "type" (car l)) (cons "target" (str (cadr l)))) 'null))
            (cons "carries" (vec (request-carries r) symbol->string))
            (cons "took" (if (pair? a) (head-value a) 'null))
            (cons "alternatives" (vec (request-alts r) str))
            (cons "guessed" (request-guessed? r)))))

  (define (applied-status r)
    (case (request-operation r)
      ((put) (if (eq? (request-pre r) 'create) 201 200))
      ((move trash) 200)
      ((purge) 204)
      ((link) 201)
      ((unlink) 204)
      (else (assertion-violation 'applied-status "no such operation" r))))

  (define (code-status code)
    (case code ((not_found unknown_request) 404) ((precondition_failed restored) 412) (else 409)))

  ;; node-revision : Server Symbol -> (U Natural 'null)
  ;; The node's revision now, as a replay's or a found lookup's item shows
  ;; its node: null once purged.
  (define (node-revision s node)
    (let ((n (assq node (server-nodes s))))
      (if (and n (cadr n) (not (eq? (caddr n) 'purged))) (cadr n) 'null)))

  ;; answer-value : Request Answer (U Natural 'null) Boolean -> Object
  ;; NODE-REV, the node's revision when the server made the answer, is
  ;; shown on a replay only. MARKS?: the answer's mark too, a restore
  ;; run's file's (slice 11).
  (define (answer-value r a node-rev marks?)
    (let ((kind (car a)) (arg (cadr a)))
      (append
       (list (cons "kind" (symbol->string kind))
             (cons "status" (case kind
                              ((applied) (applied-status r))
                              ((replay kept) 200)
                              (else (code-status arg))))
             (cons "code" (if (eq? kind 'refused) (symbol->string arg) 'null))
             (cons "replayed" (eq? kind 'replay))
             (cons "echo" (caddr a))
             (cons "revision" (if (and (memq kind '(applied replay)) arg) arg 'null)))
       (if (eq? kind 'replay) (list (cons "node_revision" node-rev)) '())
       (if marks? (list (cons "mark" (symbol->string (answer-mark a)))) '()))))

  ;; lookup-value : (U (List 'found Natural [Mark]) (List 'unknown Symbol [Mark])) (U Natural 'null) Boolean
  ;;                -> Object
  ;; NODE-REV, the node's revision as the lookup answers, is shown on a
  ;; found one only. MARKS?: the answer's mark too.
  (define (lookup-value a node-rev marks?)
    (append
     (if (eq? (car a) 'found)
         (list (cons "kind" "found") (cons "status" 200) (cons "code" 'null) (cons "revision" (cadr a))
               (cons "node_revision" node-rev))
         (list (cons "kind" "unknown") (cons "status" 404) (cons "code" (symbol->string (cadr a)))
               (cons "revision" 'null)))
     (if marks? (list (cons "mark" (symbol->string (lookup-mark a)))) '())))

  ;; how? : Any -> Boolean     reuse-id's HOW in a copy's label
  (define (how? x) (and (memq x '(if-match node)) #t))

  ;; copy-mark : (Listof Any) -> (U Mark 'none)
  ;; The mark of a copy whose label or wire item ends with XS (after its
  ;; ID): the element that is no HOW; m0 when none is shown.
  (define (copy-mark xs) (or (find (lambda (x) (not (how? x))) xs) start-mark))

  (define (how-string how) (case how ((if-match) "if_match") ((node) "node") (else (symbol->string how))))
  (define (how-of s) (if (string=? s "if_match") 'if-match (string->symbol s)))

  (define (peer-value act)
    (append (list (cons "step" "peer") (cons "act" (symbol->string (car act))) (cons "node" (str (cadr act))))
            (case (car act)
              ((create move) (list (cons "parent" (str (caddr act)))))
              ((link unlink) (list (cons "type" (caddr act)) (cons "target" (str (cadddr act)))))
              (else '()))))

  ;; wire-new : Wire Wire -> (Listof Item)     what AFTER holds that BEFORE did not
  (define (wire-new before after)
    (fold-left (lambda (acc item)
                 (let loop ((xs acc) (out '()))
                   (cond ((null? xs) (reverse out))
                         ((equal? (car xs) item) (append (reverse out) (cdr xs)))
                         (else (loop (cdr xs) (cons (car xs) out))))))
               after before))

  (define (request-in c id) (entry-request (client-entry c id)))
  (define (newest-request c) (entry-request (car (reverse (client-entries c)))))

  ;; step-value : Config World World Label (Listof (Pair Item (U Natural 'null))) Boolean -> Object
  ;; MADE holds, for each answer put on the wire so far, its node's
  ;; revision when the server made it: what a replay's item shows.
  ;; MARKS? (a restore run's file, slice 11): each copy's mark, each
  ;; answer's and each read's, the sync's reads, the mark a restore gives.
  (define (step-value cfg before after label made marks?)
    (let* ((cb (world-client before)) (ca (world-client after)) (id (and (pair? (cdr label)) (cadr label)))
           (how (and id (find how? (cddr label))))
           (sb (world-server before)))
      (define (base step) (list (cons "step" step) (cons "id" (str id))))
      (define (answer-of item) (answer-value (request-in cb id) (caddr item) (cdr (assoc item made)) marks?))
      (define (mark-member m) (if marks? (list (cons "mark" (symbol->string m))) '()))
      ;; the copy a send or a reuse put on the wire: its mark
      (define (sent-mark)
        (copy-mark (cddr (find (lambda (i) (eq? (car i) 'copy)) (wire-new (world-wire before) (world-wire after))))))
      (case (car label)
        ((send) (append (base "send") (mark-member (sent-mark))))
        ((drop) (if how
                    (append (base "drop_reused") (list (cons "how" (how-string how))) (mark-member (copy-mark (cddr label))))
                    (append (base "drop") (mark-member (copy-mark (cddr label))))))
        ((arrive)
         (let ((item (find (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) id)))
                           (wire-new (world-wire before) (world-wire after)))))
           (if how
               (append (base "arrive_reused") (list (cons "how" (how-string how)))
                       (mark-member (copy-mark (cddr label)))
                       (list (cons "answer" (answer-of item))))
               (append (base "arrive") (mark-member (copy-mark (cddr label)))
                       (list (cons "answer" (answer-of item)))))))
        ((deliver lose)
         (let ((item (find (lambda (i) (and (eq? (car i) 'answer) (eq? (cadr i) id)))
                           (wire-new (world-wire after) (world-wire before)))))
           (append (base (symbol->string (car label))) (list (cons "answer" (answer-of item))))))
        ((restart) (list (cons "step" "restart")))
        ((restore) (append (list (cons "step" "restore")) (mark-member (server-mark (world-server after)))))
        ((sync)
         (list (cons "step" "sync") (cons "mark" (symbol->string (server-mark sb)))
               (cons "reads" (vec (client-sync-nodes cb)
                                  (lambda (n) (list (cons "node" (str n)) (cons "head" (head-value (head-view sb n)))))))))
        ((upgrade) (list (cons "step" "upgrade")))
        ((peer) (peer-value (cdr label)))
        ((give-up)
         (append (base "give_up")
                 (list (cons "successor" (if (null? (cddr label)) 'null (request-value (newest-request ca)))))))
        ((read)
         (append (list (cons "step" "read") (cons "node" (str (cadr label)))
                       (cons "head" (head-value (head-view sb (cadr label)))))
                 (mark-member (server-mark sb))))
        ((ask) (append (base "ask")
                       (list (cons "answer" (lookup-value (caddr label)
                                                          (node-revision sb (request-node (request-in cb id)))
                                                          marks?)))))
        ((probe) (list (cons "step" "probe") (cons "answer" (lookup-value (cadr label) 'null marks?))))
        ((reuse)
         (append (base "reuse")
                 (list (cons "how" (how-string (caddr label))))
                 (mark-member (sent-mark))
                 (list (cons "request" (request-value (reused-request cfg (request-in cb id) (caddr label)))))))
        ((merge)
         (let ((r (newest-request ca)))
           (append (base "merge")
                   (list (cons "head" (head-value (head-view sb (request-node r)))))
                   (mark-member (server-mark sb))
                   (list (cons "request" (request-value r))))))
        ((next) (list (cons "step" "next") (cons "request" (request-value (newest-request ca)))))
        (else (assertion-violation 'step-value "no such step" label)))))

  ;; belief-value : Flags Client Entry Boolean -> Object
  ;; MARKS?: the mark its copies are now sent with, or lost (slice 11), or
  ;; "check m1" while a sync holds it back (N10).
  (define (belief-value flags c e marks?)
    (let ((b (client-belief flags c e)))
      (append
       (list (cons "id" (str (request-id (entry-request e))))
             (cons "belief" (if (pair? b) "landed" (symbol->string b)))
             (cons "revision" (if (and (pair? b) (cadr b)) (cadr b) 'null))
             (cons "given_up" (entry-given-up? e))
             (cons "covered" (client-covered? flags e)))
       (if marks?
           (let ((m (entry-mark e)))
             ;; held back by a sync, to be checked (N10): "check m1"
             (list (cons "mark" (if (pair? m) (string-append "check " (symbol->string (cadr m))) (symbol->string m)))))
           '()))))

  (define (split s sep)
    (let ((n (string-length s)) (k (string-length sep)))
      (let loop ((i 0) (from 0) (acc '()))
        (cond ((> (+ i k) n) (reverse (cons (substring s from n) acc)))
              ((string=? (substring s i (+ i k)) sep)
               (loop (+ i k) (+ i k) (cons (substring s from i) acc)))
              (else (loop (+ i 1) from acc))))))

  (define (props-of msg)
    (map (lambda (seg) (let loop ((i 0))
                         (cond ((= i (string-length seg)) seg)
                               ((char=? (string-ref seg i) #\:) (substring seg 0 i))
                               (else (loop (+ i 1))))))
         (split msg " | ")))

  ;; broken : Config World -> (Listof String)
  (define (broken cfg w)
    (let ((inv (model-invariant cfg w))
          (fin (and (null? (model-next cfg w)) (model-final cfg w))))
      (append (if inv (props-of inv) '()) (if fin (props-of fin) '()))))

  (define (node-value n)
    (list (cons "node" (str (car n))) (cons "kind" (list-ref n 5)) (cons "revision" (or (cadr n) 'null))
          (cons "state" (str (caddr n))) (cons "parent" (str (cadddr n)))
          (cons "content" (vec (list-ref n 4) symbol->string))))

  ;; link-value : Link -> Object     (source type target)
  (define (link-value l)
    (list (cons "source" (str (car l))) (cons "type" (cadr l)) (cons "target" (str (caddr l)))))

  ;; change-value : Row -> Object     (seq node op rev type target id maker blind)
  ;; A change row as the server holds it at the end: REQUEST the ID stamped
  ;; on it, or null. A conformance check sees a wrong stamp here.
  (define (change-value r)
    (list (cons "seq" (list-ref r 0)) (cons "node" (str (list-ref r 1)))
          (cons "op" (list-ref r 2)) (cons "revision" (list-ref r 3))
          (cons "request" (str (list-ref r 6)))))

  ;; trace-steps : Config (Listof Label) [Boolean] -> (Listof Object)
  ;; One step's object for each label, followed from the start; with the
  ;; marks when MARKS? (#f when not given: a file of slice 10's).
  (define trace-steps
    (case-lambda
      ((cfg labels) (trace-steps cfg labels #f))
      ((cfg labels marks?)
       (let ((r (explore-follow (model-start cfg) (lambda (w) (model-next cfg w)) labels)))
         (unless (eq? (car r) 'path)
           (assertion-violation 'trace-steps "the trace has a step the model does not offer" r))
         (let loop ((ws (cadr r)) (ls labels) (made '()) (acc '()))
           (if (null? ls)
               (reverse acc)
               (let* ((before (car ws)) (after (cadr ws))
                      (made (append (map (lambda (item)
                                           (cons item (node-revision (world-server after)
                                                                     (request-node (request-in (world-client before)
                                                                                               (cadr item))))))
                                         (filter (lambda (i) (eq? (car i) 'answer))
                                                 (wire-new (world-wire before) (world-wire after))))
                                    made)))
                 (loop (cdr ws) (cdr ls) made (cons (step-value cfg before after (car ls) made marks?) acc)))))))))

  ;; trace-value : Config String String (Listof Symbol) (Listof Label) Boolean -> Object
  ;; MARKS?: the end shows the file's mark, and each belief its request's.
  (define (trace-value cfg name kind expect labels marks?)
    (let* ((r (explore-follow (model-start cfg) (lambda (w) (model-next cfg w)) labels))
           (end (car (reverse (cadr r))))
           (c (world-client end)) (flags (config-ref cfg 'flags)))
      (list (cons "name" name)
            (cons "kind" kind)
            (cons "expect" (vec expect symbol->string))
            (cons "steps" (list->vector (trace-steps cfg labels marks?)))
            (cons "end" (append
                         (list (cons "broken" (list->vector (broken cfg end)))
                               (cons "contract" (symbol->string (client-contract c)))
                               (cons "requests" (vec (client-entries c) (lambda (e) (belief-value flags c e marks?))))
                               (cons "nodes" (vec (server-nodes (world-server end)) node-value))
                               (cons "links" (vec (server-links (world-server end)) link-value))
                               (cons "changes" (vec (reverse (server-changes (world-server end))) change-value)))
                         (if marks? (list (cons "mark" (symbol->string (server-mark (world-server end))))) '()))))))

  ;; run-value : Config (Listof Object) -> Object
  ;; A run's settings and start world, and its traces.
  (define (run-value cfg traces)
    (let ((w (model-start cfg)))
      (list (cons "scenario" (scenario-name (config-scenario cfg)))
            (cons "server" (symbol->string (config-ref cfg 'server)))
            (cons "mode" (symbol->string (config-ref cfg 'mode)))
            (cons "client" (vec (config-ref cfg 'flags) symbol->string))
            (cons "contract" (symbol->string (start-contract cfg)))
            (cons "properties" (vec (config-ref cfg 'properties) symbol->string))
            (cons "bounds" (map (lambda (k) (cons (symbol->string k) (config-ref cfg k)))
                                '(ids copies peer losses restarts restores give-ups upgrades)))
            (cons "start" (list (cons "nodes" (vec (server-nodes (world-server w)) node-value))
                                (cons "links" (vec (server-links (world-server w)) link-value))
                                (cons "requests" (vec (client-entries (world-client w))
                                                      (lambda (e) (request-value (entry-request e)))))))
            (cons "traces" (list->vector traces)))))

  ;; export-file : String -> Object
  ;; The file NAME: a depth run's traces, or the named traces filed under
  ;; NAME, grouped by run. A restore run's file (mark-files) shows the
  ;; marks; no other does.
  (define (export-file name)
    (let ((depth (or (assoc name depth-runs) (assoc name restore-depth-runs)))
          (marks? (and (member name mark-files) #t)))
      (list (cons "format" "techo-request-traces/1")
            (cons "file" name)
            (cons "runs"
                  (if depth
                      (let* ((cfg (model-config (scenario-of-name (cadr depth)) (caddr depth)))
                             (ts (explore-traces (model-start cfg) (lambda (w) (model-next cfg w))
                                                 (cadddr depth) model-hash))
                             (ts (let take ((ts ts) (k (list-ref depth 4)))
                                   (if (or (null? ts) (= k 0)) '() (cons (car ts) (take (cdr ts) (- k 1)))))))
                        (vector (run-value cfg (let loop ((ts ts) (i 1) (acc '()))
                                                 (if (null? ts)
                                                     (reverse acc)
                                                     (loop (cdr ts) (+ i 1)
                                                           (cons (trace-value cfg (string-append "depth " (number->string i))
                                                                              "depth" '() (car ts) marks?)
                                                                 acc)))))))
                      (let* ((ns (filter (lambda (n) (string=? (named-file n) name))
                                         (append named-traces restore-traces)))
                             (groups (fold-left (lambda (acc n)
                                                  (let ((key (list (named-scenario n) (named-settings n))))
                                                    (if (assoc key acc)
                                                        (map (lambda (g) (if (equal? (car g) key) (append g (list n)) g)) acc)
                                                        (append acc (list (list key n))))))
                                                '() ns)))
                        (when (null? ns) (assertion-violation 'export-file "no such file" name))
                        (list->vector
                         (map (lambda (g)
                                (let ((cfg (named-config (cadr g))))
                                  (run-value cfg (map (lambda (n) (trace-value cfg (named-name n)
                                                                               (symbol->string (named-kind n))
                                                                               (named-expect n) (named-trace n) marks?))
                                                      (cdr g)))))
                              groups))))))))

  ;;; Back from JSON: a step's object to its label

  (define (get o k) (let ((p (assoc k o))) (if p (cdr p) (assertion-violation 'get "no such member" k))))
  (define (sym-of v) (if (eq? v 'null) #f (string->symbol v)))

  ;; with-mark : Object (Listof Any) -> (Listof Any)
  ;; XS, and O's mark after it when O shows one that is not m0: as the
  ;; model writes a copy's, an answer's and a lookup's (slice 11).
  (define (with-mark o xs)
    (let ((p (assoc "mark" o)))
      (if (and p (not (string=? (cdr p) "m0"))) (append xs (list (string->symbol (cdr p)))) xs)))

  (define (answer-sexp o)
    (let ((kind (string->symbol (get o "kind"))) (rev (get o "revision")))
      (with-mark o
                 (list kind
                       (case kind
                         ((applied replay) (if (eq? rev 'null) #f rev))
                         ((kept) #f)
                         (else (string->symbol (get o "code"))))
                       (get o "echo")))))

  ;; steps->labels : (Vectorof Object) -> (Listof Label)
  ;; The labels the steps of a trace's value were made from, as a parsed
  ;; file gives them back; a copy's mark, an answer's and a lookup's where
  ;; the file shows them (a restore run's).
  (define (steps->labels steps)
    (map (lambda (o)
           (let ((step (get o "step")))
             (define (id) (sym-of (get o "id")))
             (define (lookup a) (with-mark a (if (string=? (get a "kind") "found")
                                                 (list 'found (get a "revision"))
                                                 (list 'unknown (string->symbol (get a "code"))))))
             (cond ((string=? step "send") (list 'send (id)))
                   ((string=? step "drop") (with-mark o (list 'drop (id))))
                   ((string=? step "drop_reused") (with-mark o (list 'drop (id) (how-of (get o "how")))))
                   ((string=? step "arrive") (with-mark o (list 'arrive (id))))
                   ((string=? step "arrive_reused") (with-mark o (list 'arrive (id) (how-of (get o "how")))))
                   ((string=? step "reuse") (list 'reuse (id) (how-of (get o "how"))))
                   ((string=? step "upgrade") '(upgrade))
                   ((string=? step "probe") (list 'probe (lookup (get o "answer"))))
                   ((string=? step "deliver") (list 'deliver (id) (answer-sexp (get o "answer"))))
                   ((string=? step "lose") (list 'lose (id) (answer-sexp (get o "answer"))))
                   ((string=? step "restart") '(restart))
                   ((string=? step "restore") '(restore))
                   ((string=? step "sync") '(sync))
                   ((string=? step "peer")
                    (let ((act (string->symbol (get o "act"))) (node (sym-of (get o "node"))))
                      (cons 'peer
                            (case act
                              ((create move) (list act node (sym-of (get o "parent"))))
                              ((link unlink) (list act node (get o "type") (sym-of (get o "target"))))
                              (else (list act node))))))
                   ((string=? step "give_up")
                    (let ((s (get o "successor")))
                      (if (eq? s 'null) (list 'give-up (id)) (list 'give-up (id) (sym-of (get s "id"))))))
                   ((string=? step "read") (list 'read (sym-of (get o "node"))))
                   ((string=? step "ask") (list 'ask (id) (lookup (get o "answer"))))
                   ((string=? step "merge") (list 'merge (id) (sym-of (get (get o "request") "id"))))
                   ((string=? step "next") (list 'next (sym-of (get (get o "request") "id"))))
                   (else (assertion-violation 'steps->labels "no such step" step)))))
         (vector->list steps)))
)
