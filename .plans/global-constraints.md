# Global constraints

These rules bind every task brief. Each cites the decision record in
[decisions/](decisions/) it comes from, or `AGENTS.md`. If a rule here and its record
disagree, the record wins and this file gets fixed.

## Platform and stack

- **Linux only.** CI runs on Linux; no macOS runner (ADR-0001, `AGENTS.md`). The
  Makefile's everyday targets also run on macOS, for development, tested by hand
  (ADR-0001, amended 2026-11-24).
- **A docs-only pull request runs the docs' checks, not every suite**
  (ADR-0017). No suite, script or library but `tests/test-openapi.sps` reads
  a file under `docs/`, `CHANGELOG.md`, or `.plans/` outside `.plans/machines`,
  and none builds such a path at run time. `make check-ci` holds the first.
- **Chez Scheme 10.4.1 or later, threaded** (ADR-0001).
- **SQLite 3.44 or later, with FTS5** (slice 7b: `group_concat` with
  `ORDER BY`, `octet_length`). CI runs 3.45.1.
- **The stack is fixed:** circuit, chez-sqlite3, chez-curl, threading, SRFI-64,
  chez-sodium, unique-id; and from the index, jsonparse and chez-uri (ADR-0001,
  amended 2026-11-27), and chez-libuv, which only `(techo health)` imports
  (ADR-0001, amended 2026-11-30). A new dependency needs a decision record (ADR-0001).
- **Akku 1.2.0** manages what the Akku index holds (ADR-0001).
- **The owner's libraries outside the index are git submodules under `vendor/`,** each
  pinned at a commit. Techo's `Akku.manifest` names the index dependencies each one
  needs, and `make check-pins` holds them together (ADR-0011).
- **chez-http-server 0.12.0 comes from the submodule `vendor/chez-http-server`,** ahead
  of Akku's 0.11.0, until the index has it. The manifest keeps `^0.11.0` (ADR-0011,
  amended 2026-11-23).
- **On a Guix host, every build and test runs through `scripts/guix-env`** (ADR-0001,
  `AGENTS.md`).

## Code

- **Functional core, imperative shell.** Validation, state machines and revision logic
  are pure. Handlers, SQLite, the clock and entropy are the shell (`AGENTS.md`).
- **Libraries are R6RS `.sls`,** each holding its own code. No exported variable is
  assigned (`AGENTS.md`).
- **Every exported procedure has a Typed Racket style signature comment**
  (`AGENTS.md`).
- **Behaviour with states is a transition table** and a pure step function, never
  scattered conditionals (ADR-0007).

## The API

- **REST with JSON.** A command is a `POST` to a sub-resource (ADR-0002).
- **Every refusal uses the one error format:** RFC 9457 problem details with a `code`
  member (ADR-0002, amended 2026-11-24). A handler refuses through `(techo errors)`.
- **Every list is paged, with a server-side cap:** `limit` (50, at most 100) and
  `after` (ADR-0002, amended; ADR-0008). The feed's page answers `cursor`,
  never `null`, where a list answers `next` (ADR-0002, amended 2026-11-29).
- **No change row is deleted,** and the feed answers each with the node as
  it is now, or none for a purged node (ADR-0004, amended 2026-11-29).
- **A cursor carries the file's restore mark,** and one whose mark is not
  the file's is expired, the zero cursor too. Its digest covers the whole
  change row (ADR-0004, amended 2026-11-30).
- **No statement on `changes` holds two aggregates** (traps.md).
- **A time in the API is whole milliseconds since 1970, UTC** (ADR-0002, amended).
  The one exception is a When in props: a date, a local time or a moment, as a
  string, never converted or compared by the server (ADR-0002, amended
  2026-11-27).
- **Routes live under `/v1`,** but `/health` (ADR-0002, amended).
- **Every write to a node carries `If-Match`,** or `If-None-Match: *` to make it.
  Stale answers 412, neither 428 (ADR-0004, amended 2026-11-25). The one
  exception: a bulk move's children, moved on the node's `If-Match` (ADR-0004,
  amended 2026-11-26). A link is no write to a node and takes no precondition
  (ADR-0004, amended 2026-11-26, links).
- **`If-Match` is one revision in quotes.** `*`, a list and a weak tag are refused
  (ADR-0004, amended).
- **A node's id is a UUID of version 7** (ADR-0004, amended).
- **A request's JSON is checked in time linear in its size** (slice 4's plan
  review).
- **No body is read before the key is known to be good.** A write with a body
  checks the key in a read job first, and again in its own job (ADR-0006, amended
  2026-11-25). Login has no key: its body is capped at 16 KiB.
- **A write's time is read after its body has arrived** (ADR-0006, amended).

## Data

- **Every change to a node bumps its revision,** and a change of content appends
  a snapshot, in one transaction. A change of state appends none (ADR-0004,
  amended 2026-11-25).
- **A link made or removed changes no node's row.** It writes one change row
  on its source, at the source's present revision (ADR-0004, amended
  2026-11-26, links).
- **Both ends of a link are live nodes of its owner,** and only the code keeps
  it so. A purge removes the node's links, both ways (ADR-0003, amended
  2026-11-26, links).
- **A link's answer is `link-command`'s.** The job reads whether the link is
  there first; no `INSERT OR IGNORE` (ADR-0007, amended 2026-11-26; traps.md).
- **A statement that reads or deletes links by target names `links_target`;**
  one by source never does; a typed page compares the id alone. A test holds
  each plan (traps.md).
- **History is append-only,** but for a purge, which removes a node's. A restore
  is a new revision (ADR-0004, amended). A rename or removal of a tag bumps a
  node and appends no snapshot (Tags, below).
- **A node's content is its newest snapshot's** (ADR-0004, amended).
- **A purged node's row stays, and no query that answers a client reads it.**
  Its id is never used again (ADR-0004, amended). Search's cursor reads a
  purged row's `num` and nothing else (ADR-0002, amended 2026-11-28).
- **Stale is answered before the state, and the state before the kind,** by one
  pure function (ADR-0007, amended 2026-11-25). Then the new parent, then the
  children (ADR-0007, amended 2026-11-26).
- **The nodes of an account are a forest,** and only the code keeps it so: the
  foreign key on `parent` takes a loop and a purged row (ADR-0003, amended
  2026-11-26).
- **A recursive statement is written `FROM <cte> CROSS JOIN nodes`,** has its
  own cap, and has its plan held by a test (traps.md).
- **A move answers no body and writes no snapshot** (ADR-0004, amended
  2026-11-26).
- **No row's parent is a purged row** (ADR-0003, amended 2026-11-26).
- **Every change gets the owner's next sequence number,** in the same transaction
  (ADR-0004).
- **The server never interprets or merges a body** (ADR-0005).
- **Every query is scoped to the owner.** No handler reads another account's rows
  (ADR-0003). The one exception is `node-in-use?`, which reads an id alone
  (ADR-0003, amended 2026-11-25), as `key-by-hash` is the one for keys. A test
  holds it over `node-store-statements`: every statement there names the owner,
  but that one, the inserts, `SELECT changes()`, and `rebuild-index`,
  `index-rows` and `index-check`, which no client reaches (ADR-0003, amended 2026-11-28),
  and the restore mark's read and write and `live-nodes`, backup's count
  (ADR-0003, amended 2026-11-30). The
  test refuses ` OR ` in a statement, so a filter is a `coalesce` or a `CASE`.
- **The node store's SQL is in `node-store-statements`,** and nowhere else: a
  test reads the source for a statement written in place (slice 4's closing
  review). The `search rebuild` command's SQL is there too.
- **A list never selects a body.** A test holds it on the statements' text and
  plans: the answers cannot show it (slice 4's closing review).
- **Search reads a body only for its excerpt,** 240 characters of the newest
  body (Search, below).
- **A node's kind never changes** (ADR-0003, amended).
- **A body is kept once, in its snapshot.** A node's row holds none (ADR-0004,
  amended).
- **A state change answers no body and reads none** (ADR-0002, amended
  2026-11-25).
- **A node's integer key never leaves the database** (ADR-0004, amended).
- **A large column is its table's last** (ADR-0004, amended; traps.md).
- **No raise in a node's job carries a title, a body, props or a search's
  `q`:** a job's raise is
  logged whole (ADR-0013).
- **Props are judged before the job,** on the loop's thread, in time linear in
  the request. A job compares a Task's `status` and `closed` and nothing more
  (slice 6's plan review).
- **Props only grow:** a member is added, optional, with a default, last in its
  object; no rule on a value is tightened (ADR-0003, amended 2026-11-27).
- **Stored props are canonical:** one text for one value, at most 4,096 bytes
  (ADR-0003, amended 2026-11-27).
- **A Task's status changes only by a command,** and `closed` is there exactly
  when it is not `TODO` (ADR-0004 and ADR-0007, amended 2026-11-27).
- **A replace with no `props` keeps them** (ADR-0004, amended 2026-11-27).
- **A Task's command answers no body, and reads one only once it is
  accepted** (slice 6's plan review).
- **The five kinds are fixed,** and props are validated per kind before any write
  (ADR-0003).

## The database

- **One doorway.** A handler reaches SQLite only through `db-write` and `db-read`
  (ADR-0008, ADR-0013).
- **A job is one transaction, and the doorway owns it.** A job never runs `BEGIN`,
  `COMMIT`, `ROLLBACK`, a savepoint or a `PRAGMA` (ADR-0013).
- **A job sees a handle, never the connection** (ADR-0013).
- **A request that writes and then reads its own change does both in one write job**
  (ADR-0013).
- **Nothing waits inside a job:** no `await`, no `sleep-ms`, no body read. Read the
  request first. A job never calls `exit` (ADR-0008, ADR-0013).
- **A job is handed plain data, never a parameter** (ADR-0013).
- **A job changes no schema,** temporary objects included: a temporary trigger stays
  on the connection for every later job (ADR-0013, probed by its closing review).
- **Every job checks the file's version first.** It is what holds when someone
  migrates beside a running server (ADR-0013).
- **A 503 from the database is a "no". A 500 or no answer to a write is a "maybe"**
  (ADR-0008, ADR-0013).
- **Readers stop before the writer** (ADR-0013).
- **WAL mode, foreign keys on, a busy timeout set** (ADR-0008, ADR-0009). A
  connection that writes limits the `-wal` to 16 MiB and has `secure_delete` on
  (ADR-0008 and ADR-0004, amended 2026-11-26). `migrate`'s
  connection alone has foreign keys off, and checks them before each commit
  (ADR-0012). Migration 8 and a search rebuild write the whole index in one
  transaction, so the `-wal` passes the limit until the commit: 75 MiB at
  50,000 notes.
- **A connection is opened with `open-techo-db`,** where the settings live once
  (ADR-0012).
- **The version is `user_version`, and the id is `application_id`.** There is no
  bookkeeping table (ADR-0012).
- **A shipped migration is never edited.** A change is a new migration (ADR-0012).
- **Migrations only go forward,** each a list of single statements. None begins or
  ends a transaction, attaches a database, or is a `PRAGMA` (ADR-0012).
- **A table arrives with the slice that uses it,** in that slice's migration
  (ADR-0012).
- **Table conventions:** `STRICT`; ids as 16-byte blobs; times as whole milliseconds
  since 1970, UTC; JSON as text with a `json_valid` check; a `CREATE INDEX` on an owner-scoped
  table begins with the owner; foreign keys declared (ADR-0012). A view and a
  virtual table are not `STRICT` (ADR-0012, amended 2026-11-28).
- **A file that will be refused is opened only read-only** (ADR-0012).
- **`serve` starts only on a current file in WAL.** Stop the server before migrating,
  and before a restore (ADR-0012, ADR-0013). `techo backup` may run beside a
  server; `techo restore` refuses to (ADR-0009, amended 2026-11-30).
- **Every command that opens the database takes the run lock first:**
  `flock` on the database's directory (a link's target's), shared, in
  `techo.sps`, held to the process's end. `techo restore` takes it
  exclusive. A new command that opens the database is added to
  `(techo cli)`'s `command-lock`. One database a directory (ADR-0009,
  amended 2026-11-30).
- **Restore needs every other program to have closed the database.** It
  scans `/proc` while it holds the file and refuses on a hit. It cannot
  see another user's process when not root (in a container, root needs
  `CAP_SYS_PTRACE` too), one in another pid namespace
  (the host, another container), or one that opens the file after the
  scan (ADR-0009, amended 2026-11-30).
- **A command that takes the run lock refuses a `TECHO_DB_PATH` that is a
  link to nothing** (ADR-0009, amended 2026-11-30).
- **While restore holds the live file it never opens it another way:**
  closing any descriptor of a file drops the process's POSIX locks on it
  (traps.md).
- **`backup` and `restore` need Linux with glibc 2.33 or later** (owner,
  2026-11-30, V5).
- **A file a command makes gets its name only when whole:** written under a
  temporary name of its own, renamed without replacing, the directory
  synced. The only foreign calls of Techo's own are `(techo files)`'s, into
  libc (ADR-0009, amended 2026-11-30).
- **`techo restore` never writes the backup it reads** (ADR-0009, amended
  2026-11-30). `techo search rebuild` may run
  beside a server: writes wait, then answer 503 (slice 7b's H5).

## Login

- **Login is refused before any reading or hashing** when its email or address is
  over the limit (ADR-0006, amended 2026-11-25).
- **A wrong email and a wrong password get the same answer and do the same work**
  (ADR-0006, amended).
- **A try is forgiven only where nothing was checked** (ADR-0006, amended).
- **Only `login-read` and `login-write` reach the database without a key,** and only
  the login route calls them (ADR-0006, amended).
- **A password is normalised to NFC** before it is hashed or verified, and never
  comes from the command line (ADR-0006, amended).
- **Hashing runs on the hasher's one thread,** never the loop's (ADR-0013, amended).
- **`TECHO_BEHIND_PROXY` is a count,** and the client's address is the Nth from the
  end of `X-Forwarded-For` (ADR-0009, amended).

## Secrets

- **A password is hashed with argon2id.** It is never logged, and never put in a
  condition's message (ADR-0006). A job's raise is logged whole, so this binds every
  job (ADR-0013).
- **An API key is stored only as its hash,** and shown once (ADR-0006).
- **An API key is 32 random bytes, found by its BLAKE2b hash on a unique index.** A raw
  secret or a signature is compared with `constant-time-bytevector=?`, never
  `bytevector=?` (ADR-0006, amended 2026-11-23).
- **Login is rate-limited before any hashing** (ADR-0006).
- **A key is hashed on the loop's thread, and only its hash enters a job** (ADR-0006,
  amended 2026-11-24).
- **A route reaches the database only through `db-read-as`, `db-write-as`,
  `db-write-with-body-as` and `db-read-with-body-as`** (ADR-0006, amended
  2026-12-04), which check the key in the request's own job. Only `techo.sps` names `db-read` and
  `db-write` (ADR-0006, amended).
- **A refusal leaves a job as `&refusal`,** which holds a code and an account id and
  nothing of the request (ADR-0006, amended).
- **A handler performs the command the key table's step names.** It decides no answer
  on its own (ADR-0007; ADR-0006, amended).
- **A read never writes `last_used`** (ADR-0006, amended).
- **No key makes a key,** and a key regenerates only itself (ADR-0006, amended).
- **The request log holds no query string, header or body** (ADR-0009, amended
  2026-11-24).

## Operations

- **All configuration comes from the environment** (ADR-0009).
- **`TECHO_DB_PATH` is absolute and names a file,** with no trailing slash: SQLite and
  Chez must agree on whether it exists (ADR-0012).
- **The server logs to standard output** (ADR-0009). A line is one write, from the
  loop's thread: lines from two threads run together (ADR-0013's plan, probed).
- **`techo health` opens no database and takes no run lock.** It reads the
  server's address by chez-http-server's `address-from-environment`
  (ADR-0009, amended 2026-11-30, the image).
- **The image is built by `make image`, on the host, from a commit,** and
  held by `make check-image`. Its case 1 holds the image's settings whole:
  a change to `image/Dockerfile` changes that text too. Everything `check-image` makes is named
  `techo-check-`, and it removes only that, with its containers' unnamed
  volumes (ADR-0009, amended 2026-11-30).
- **A container needs 256 MiB:** commands run by `docker exec` count
  against the server's limit (ADR-0009, amended 2026-11-30).
- **The compiled program is the same twice.** `scripts/compile-program.ss`
  sets Chez's session key; `make check-program` holds it (traps.md).
- **One binary is the server and the CLI** (ADR-0009). Backup and restore are
  commands of it (ADR-0009, amended 2026-11-30).

## Tests

- **Test first, and watch each test fail** (`AGENTS.md`).
- **A state machine's table is checked exhaustively,** and its handlers by model-based
  tests against real SQLite (ADR-0007).
- **Integration tests drive the running server with chez-curl** (ADR-0001).
- SRFI-64's traps are in `AGENTS.md`, "Testing & mutation discipline". They bind.

## Process

- **A slice is one pull request,** squash-merged, with a close-out in
  [progress.md](progress.md).
- **A decision changes by a new or amended record,** never by an edit here alone.
- **Agents do not commit or push** unless the owner asks.

## Tags (slice 7a; ADR-0002, 0003 and 0004, amended 2026-11-27)

- **A tag is stored in one form,** and that form is a fixed point: folding a
  stored tag gives the same tag. An unassigned code point as sent is refused;
  then NFKC, lower case, NFKC, dashes to `-`, trim, spaces to `-`. The form
  begins with no combining mark and holds no control, invisible, private-use
  or unassigned code point (ADR-0003, amended 2026-11-28).
- **A tag rule, once shipped, may only widen:** every route that takes a tag
  folds it, so a stored tag must stay its own stored form.
- **`unassigned-char?` and `mark-char?` are the only rules that read Chez's
  tables.** `test-chars.sps` pins their counts (814,730 and 2,543 in Unicode
  17). A changed count on a Chez upgrade means rereading the tag records.
- **A sent tag over 256 characters is refused before it is folded.** Folding
  is on the loop's thread.
- **A tag is judged before any job.** A request refused for its tags makes no
  write job, and no raise carries a tag.
- **A rename or removal of a tag** changes at most 500 nodes a call, and
  stops sooner where their newest bodies pass 1 MiB in all, never under one
  node (ADR-0004, amended 2026-11-28). It bumps
  each, writes one change row of op `tags` for each and no snapshot, and
  takes no `If-Match`. These are the exceptions to "every write carries
  `If-Match`" and "a change of content appends a snapshot".
- **A node's present tags are its rows in `node_tags`.** A snapshot written
  takes its tags from those rows in the same statement.
- **`revisions.tags` is behind `body`:** the one exception to "a large column
  is its table's last".
- **Every statement on `node_tags` names the owner,** and its index begins
  with the owner. No `INSERT OR IGNORE`.

## Search (slice 7b; ADR-0002, 0003, 0004, 0005, 0012 and 0013, amended 2026-11-28)

- **The index is `nodes_fts`,** FTS5 over the view `nodes_text`, its rowid a
  node's `num`: owner in hex, title, newest body, tags, a Contact's words.
- **The store keeps the index, by `forget` before a change and `learn` after
  it,** in the change's own transaction. No trigger. Every path through
  `write-node!` runs both: a refused write learns its unchanged row back
  before it raises. Any other raise leaves the index whole only because the
  job rolls back: no code catches a raise inside a job.
- **`forget` must see the row as it was indexed.** A row written straight
  into a table, as a test's seed is, wants a rebuild before the first request.
- **No character of `q` is SQLite's syntax:** each term is quoted, a quote in
  it doubled. A `q` with U+0000 is refused.
- **The owner is inside the match,** as a column filter on the owner's hex,
  and again on `nodes`.
- **`q` is 1 to 256 characters, at most 10 terms and 16 words, at most one
  prefix term,**
  a prefix of at least 2 letters or digits. Repeated terms are dropped. A
  refusal is a 400 before any job. The one-prefix limit has no end date
  (slice 7c's D5): a prefix costs by the whole server's data.
- **`q` is not folded.**
- **A Contact's words are `nodes.words`,** computed in SQL by one expression,
  the migration's. `contact-words` is the tests' oracle only.
- **A purge forgets the node and sets `words` to `''`.** Its words are gone
  from search at once; their bytes may stay in the file until a rebuild run
  with the server stopped.
- **An excerpt is 240 characters of the newest body around its first
  match** (80 before it; moved back to fill 240 near the end), always a
  string. It is the opening when the body has no match, is over 16 KiB in
  bytes, or holds U+0001. No `snippet`. `highlight` only under that cap: its
  cost is the square of a row's matches too (traps.md).
- **Only a read is interrupted** (slice 7c; ADR-0013, amended 2026-11-29):
  by the doorway alone, inside the read cell's mutex, and only while the
  cell says running. Never after done: an interrupt in the read's ROLLBACK
  closes the reader. Never a write.
- **Search shows a node by its own state,** not its folder's.
- **The integrity check is `INSERT INTO nodes_fts(nodes_fts, rank)
  VALUES('integrity-check', 1)`.** Without `rank` it checks nothing of the
  content. It is a write.
- **FTS5's `secure-delete` stays off,** and there is no prefix index
  (traps.md).
- **The tokenizer is named once, in the migration.** The one copy of its
  rules in code is `letter-or-digit?`, which the prefix floor and the cap
  on words both count by.

## Request IDs (slice 10; ADR-0014; ADR-0002, 0004, 0007 and 0008, amended 2026-12-01)

- **An ID is kept only on a change row,** by an `UPDATE` of the row the job
  just made, in the job's transaction. It is the only `UPDATE` on `changes`,
  and it names the owner, the seq and `request IS NULL`.
- **A route that takes the header writes at most one change row,** on the
  node its path names. A route that can write more refuses the header.
- **The request is asked first:** `request-command` before `node-command`,
  `task-command` and `link-command`, in the write's own job, after the key.
- **The wrapper catches nothing around the work.** A refused work raises,
  the job rolls back, nothing is stamped.
- **The header is judged before any job and any body:** its shape, and one
  only.
- **The echo goes on every answer of the thirteen routes** to a request with
  a good ID that the route itself makes. Not promised on a `401`; absent on
  a `500`, `503`, `504`, the router's own `404` and `405`, and the server's
  refusals before any handler.
- **A row's digest covers the ID only where there is one.**
- **Every statement on `changes` names the owner,** the lookup and the stamp
  too, and tests hold their plans.
- **The guide's rules for a client are the reference client's,**
  `tests/request-client.sls`: a rule changes there first, and the model
  must hold it.

## The restore mark on writes (slice 11; ADR-0015; ADR-0002, 0004, 0006, 0007 and 0014, amended 2026-12-03)

- **The mark is read once, first, in the job that reads the answer's
  data.** Never in a second job, never kept across jobs.
- **Every answer a node-routes job leads to carries `Techo-Mark`,** a
  refusal the work raises too. The key's `401`, answers made before a job,
  and the stack's own answers carry none.
- **The order in a write's job is the key, the request, the mark, the
  node:** `request-command` with the mark's verdict, or `mark-command`
  with no ID, before `node-command`, `task-command` and `link-command`.
- **`restored` is raised, so the job rolls back:** nothing written, no ID
  kept.
- **The wrapper catches nothing around the work.** `marked` raises a
  refusal again at once, from where it was raised, with `&marked` beside
  it; it never returns from the handler.
- **A sent mark is judged before any job and any body** for its shape, and
  one only. A read never judges it.
- **A cursor's last 16 digits are `mark->string` of its mark.**
- **The guide's rules for a client are the reference client's,** as for
  request IDs: a rule changes there first, and the model must hold it.

## The tags' normalise route (slice 12; ADR-0002 and 0006, amended 2026-12-04)

- **It writes nothing and takes no write job:** one read job, the key's
  check, and no `last_used`.
- **Its answer is `normalise-tag`'s, word by word:** the one function a
  write and a rename use. No second fold, no reason.
- **The entries are counted before any is read,** and folded on the loop's
  thread. **It folds every word,** where a write stops at the first it
  refuses: about 9 ms for the worst 16 KiB (ADR-0006, amended).
- **`db-read-with-body-as` is only for an answer made from the body
  alone,** the same for every account: it hands its answer no account and
  no transaction.
- **It is not `marked`:** no `Techo-Mark`.
- **The fold of every code point is pinned by two digests** in
  `tests/test-tags.sps`: each alone, and each after a letter, where a mark
  composes and a rule of place (the final sigma) shows. A change there is a broken promise of the guide's,
  the owner's to rule on, never a number to update.

## The API's description (slice 13; ADR-0016)

- **`docs/openapi.yaml` is generated.** Change `tests/openapi.sls`, run
  `make openapi`, commit both. Never edit the YAML by hand.
- **A change to a route changes the description in the same slice:** a
  new route, method, status, error code, header or answer member fails
  `tests/test-openapi.sps` until it is described and a case makes it
  happen.
- **The guide wins.** The description restates no client rule; it links
  the guide's section.
- **A request is as the server judges it; an answer is left open.**
- **A `pattern`, `format` or limit on a request is never narrower than
  the server.** A new pattern needs rows at its edges, the widest value
  the server takes and one just outside: in the suite's `body-cases` for
  a request body, in `edge-params` for a parameter. A pattern in a form
  `tests/openapi-pattern.sls` does not read fails the suite: add the form
  there, with its tests. So does a `format` the checker does not read
  (it reads `uuid` and `uri`): add it to the checker with its judge, or
  leave the format out.
- **Examples are made up and look it.** No value that could be a real
  key.

