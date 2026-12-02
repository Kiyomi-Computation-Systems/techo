#!r6rs
;;; Prints the request model's traces as JSON (slice 10, layer 1): with no
;;; argument, the name of every file, one a line; with a name, that file's
;;; text, one JSON document and a newline. Pure: it reads nothing and
;;; writes only to standard output. `make request-traces` writes each file
;;; to build/request-traces/NAME.json. tests/request-traces.sls makes the
;;; values; tests/test-request-model.sps holds that the named traces, read
;;; back from this text, are the traces it holds.
;;;
;;; The files: depth-SCENARIO, each scenario's first traces to a fixed
;;; depth, with the user free to give requests up (depth-create-replace:
;;; with a client that sends a replace before its create is answered,
;;; and no give-up); rule-9, l2, v1 to v7
;;; (no v5: its outcome is held by the suite, not as a trace), own,
;;; limits, upgrade (a server before this slice, then the new build on the
;;; same data: the client before the covered rule, and with it) and
;;; reused (a wrong client that sends a used ID on another request), the
;;; named traces.
;;;
;;; The format, "techo-request-traces/1". Names are plain; null is JSON
;;; null; a node or a request ID is a string ("A", "x1").
;;;   file      {"format", "file", "runs": [run]}
;;;   run       {"scenario", "server", "mode", "client": [flag], "contract",
;;;              "properties": [property], "bounds": {"ids", "copies",
;;;              "peer", "losses", "restarts", "restores", "give-ups",
;;;              "upgrades"}, "start": {"nodes": [node], "links": [link],
;;;              "requests": [request]}, "traces": [trace]}
;;;             server: right, or the variant (v1 v2 v3 v4 v6-none v6-wrong
;;;             v7) the new build answers as; v2 is a server before this
;;;             slice. mode: the build at the start, new, or old (it answers
;;;             as v2 until the upgrade step). client: the client's
;;;             variants (no-covered-rule: the client before the covered
;;;             rule; reuse-id: a wrong client; pipeline: a client that
;;;             sends a replace before its node's create is answered), and
;;;             give-up where the user may give a request up. contract: the client's flag at the
;;;             start, set, clear or fresh (clear, and nothing sent yet)
;;;   node      {"node", "kind", "revision", "state", "parent", "content":
;;;              [mark]}: revision null for a node never made; content the
;;;              marks of the writes in its lineage
;;;   link      {"source", "type", "target"}
;;;   request   {"id", "op": put|move|link|unlink|trash|purge, "node",
;;;              "create", "if_match", "parent", "link": {"type", "target"}
;;;              | null, "carries": [mark], "took": head | null,
;;;              "alternatives": [parent], "guessed"}: parent is a create's
;;;              or a move's new one; took what the client took the node to
;;;              be at its If-Match; guessed true when the If-Match is one
;;;              the client guessed, no answer gave it (its 404 and 412
;;;              are then never final)
;;;   head      {"revision", "content": [mark], "state", "parent"} | null
;;;             (null: a 404)
;;;   trace     {"name", "kind": shortest|given|depth, "expect":
;;;              [property], "steps": [step], "end": {"broken":
;;;              [property], "contract", "requests": [belief], "nodes":
;;;              [node], "links": [link], "changes": [change]}}
;;;             expect: what the trace is held to break; broken: what its
;;;             last world breaks (the invariant's, and final when no step
;;;             is left and the final check fails); contract: the client's
;;;             flag at the end
;;;   change    {"seq", "node", "op", "revision", "request"}: the server's
;;;             change rows at the end, oldest first; request the ID
;;;             stamped on the row, or null
;;;   belief    {"id", "belief": landed|never|kept|unknown, "revision",
;;;              "given_up", "covered"}: covered false once a copy of it
;;;              was sent while the flag was not set (its 412, 404 and
;;;              unknown_request are then never final: unknown, for review)
;;;   answer    {"kind": applied|replay|kept|refused, "status", "code",
;;;              "replayed", "echo", "revision", "node_revision"}: status
;;;              as the route answers (201 a create or a link made, 200, 204
;;;              an unlink or a purge, 404, 409, 412); revision the write's, or the
;;;              replayed item's; node_revision on a replay only: the node's
;;;              revision when the server answered (the item's node), null
;;;              once purged
;;;   lookup    {"kind": found|unknown, "status": 200|404, "code":
;;;              unknown_request|not_found|null, "revision",
;;;              "node_revision"}: node_revision on found only, as on a
;;;              replay
;;;   step, one of:
;;;     {"step": "send", "id"}              the client sends a copy
;;;     {"step": "arrive", "id", "answer"}  a copy reaches the server, which
;;;                                         answers so
;;;     {"step": "deliver", "id", "answer"} an answer reaches the client
;;;     {"step": "lose", "id", "answer"}    an answer is lost
;;;     {"step": "drop", "id"}              a copy is lost on its way
;;;     {"step": "restart"}                 the client restarts: answers in
;;;                                         flight are lost
;;;     {"step": "restore"}                 the server is put back to the
;;;                                         start, a backup's
;;;     {"step": "upgrade"}                 the old build is replaced by the
;;;                                         new on the same data; the rows
;;;                                         it made keep no ID
;;;     {"step": "probe", "answer": lookup} the client asks the lookup for
;;;                                         a fresh ID no request uses,
;;;                                         before its first send
;;;     {"step": "reuse", "id", "how": if_match|node, "request": request}
;;;                                         a wrong client sends ID on
;;;                                         another request: its If-Match
;;;                                         one up (a create's 1), or on
;;;                                         the scenario's other node
;;;     {"step": "arrive_reused", "id", "how", "answer"}  such a copy
;;;                                         reaches the server
;;;     {"step": "drop_reused", "id", "how"}  such a copy is lost
;;;     {"step": "peer", "act", "node", ...} the peer writes, trashes,
;;;                                         untrashes, purges, creates
;;;                                         ("parent"), moves ("parent"),
;;;                                         links or unlinks ("type",
;;;                                         "target")
;;;     {"step": "give_up", "id", "successor": request | null}
;;;     {"step": "read", "node", "head"}    rule 9's head read
;;;     {"step": "ask", "id", "answer": lookup}
;;;     {"step": "merge", "id", "head", "request"}  rule 4's merge, of the
;;;                                         412'd request ID, at the head
;;;     {"step": "next", "request"}         the script's next intent frozen
(import (rnrs)
        (only (jsonparse easy) json->string)
        (request-traces))

(define args (cdr (command-line)))

(if (null? args)
    (for-each (lambda (n) (put-string (current-output-port) (string-append n "\n"))) export-names)
    (begin (put-string (current-output-port) (json->string (export-file (car args))))
           (newline (current-output-port))))
(flush-output-port (current-output-port))
