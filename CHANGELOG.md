# Changelog

Each release's changes. Dates are UTC.

## Unreleased

### Added

- The build: a Makefile whose `make help` lists every target, a pinned Guix
  container reached through `scripts/guix-env`, and CI on Linux.
- Dependencies: threading and circuit's own from the Akku index, pinned by
  `Akku.lock`; circuit, chez-sqlite3 and chez-curl as git submodules under
  `vendor/`. chez-http-server 0.12.0 is a submodule too, until the index
  has it.
- `techo serve`, answering `GET /health`. A setting it refuses is named on
  standard error, with exit status 2.
- `techo version` and `techo help`.
- `techo migrate`: makes the database file, or brings it to this version's
  schema. It refuses a file from a newer Techo or from another program, and
  leaves it unchanged. The first migration only marks the file as Techo's.
- `techo serve` checks the database before it listens. It refuses, with exit
  status 1, a file that is missing, behind, newer, not Techo's, or not in WAL
  mode.
- `make machines` writes the state machines' diagrams from their tables.
- The second migration: the `accounts` and `api_keys` tables.
- The first API routes, under `/v1`, each needing an API key in
  `Authorization: Bearer`: `GET /v1/account`, `GET /v1/keys`, and
  `POST /v1/keys/{id}/revoke` and `/regenerate`. See `docs/api.md`.
- Every error is RFC 9457 problem details with a `code` member.
- A request log: one line a request on standard output.
- `techo user add --username NAME --email EMAIL` makes an account, and
  `techo user password --email EMAIL` sets a new password and revokes the
  account's keys. The password is read from standard input, never an option.
  Both work while the server runs.
- `POST /v1/login`: an email and a password make a new API key (201, shown once).
  A wrong email and a wrong password get the same answer. An account may hold 100
  active keys; the next login is a 409. New codes: `invalid_credentials`,
  `too_many_keys`, `rate_limited`.
- Login is rate limited: 5 tries for one email and 20 for one address in 15
  minutes, kept in memory, with `Retry-After`.
- `TECHO_BEHIND_PROXY`: how many proxies add to `X-Forwarded-For`, so the limit
  counts the client and not the proxy. Default `0`. `docs/running.md` explains
  how to count.
- Passwords are hashed with Argon2 (64 MiB, one at a time) on a thread of their
  own; a full queue answers 503.
- Notes. `PUT /v1/nodes/{id}` makes a node, with `If-None-Match: *`, or replaces
  its content, with `If-Match`. `GET /v1/nodes/{id}` reads one and `GET /v1/nodes`
  lists them. A node's id is a version 7 UUID the client makes.
- Every write is checked against the node's revision, which is its `ETag`: a
  stale write is a 412 and a write with no precondition a 428. New codes:
  `precondition_failed`, `precondition_required`, `kind_fixed`.
- Every write is kept, until the node is deleted. `GET /v1/nodes/{id}/revisions` lists a node's history,
  `.../revisions/{n}` reads one, and `POST .../revisions/{n}/restore` makes a new
  revision from an old one.
- A node's body may be 1 MiB, its title 1,000 characters, a request 2 MiB. A
  write's body is read only after its key has been checked.
- The third migration: the `nodes`, `revisions` and `changes` tables. Run
  `techo migrate` with the server stopped.
- A node can be put away: `POST /v1/nodes/{id}/archive`, `/unarchive`, `/trash`
  and `/untrash`, and `DELETE /v1/nodes/{id}`, which removes a trashed node and
  its history for good. All need `If-Match`. A wrong move is a `409`
  `wrong_state`.
- Every node shows its `state`. `GET /v1/nodes` lists active nodes, or another
  state with `?state=`.
- A trashed node cannot be written.
- The fourth migration: a node's `state`. Run `techo migrate` with the server
  stopped.
- The write-ahead log file shrinks back to 16 MiB after a large write. It can
  grow by the size of a deleted node's history meanwhile.
- A deleted node's text is overwritten with zeros in the database file.
- Folders: a Project holds any node and a Journal holds Notes. Give `parent`
  when making a node, or move it with `POST /v1/nodes/{id}/move`.
  `POST /v1/nodes/{id}/move-children` moves a folder's children to another,
  1,000 a call.
- Trashing or archiving a folder changes that node only, not what is in it.
- `GET /v1/nodes?parent=` lists a folder, or the top level with `null`. Every
  node shows its `parent`.
- A node that holds others cannot be deleted (`409` `has_children`).
- Three codes: `invalid_parent`, `would_loop` and `has_children`.
- The fifth migration: a node's `parent`. Run `techo migrate` with the server
  stopped.
- Links: `PUT` and `DELETE /v1/nodes/{id}/links/{type}/{target}` make and
  remove a link from one node to another. The types are `related`, `mentions`
  and `blocks`. `GET /v1/nodes/{id}/links` lists a node's links, or with
  `direction=in` what links to it.
- A link changes neither node's revision and needs no `If-Match`.
- Deleting a node deletes its links, both ways.
- The sixth migration: the `links` table. Run `techo migrate` with the server
  stopped.
- Props for each kind. A Task has `status`, `closed`, `deadline` and
  `scheduled`. A Contact holds a subset of JSContact (RFC 9553): a name's
  parts, emails, phones, addresses and more. A Note may have `at`. A Project
  and a Journal have none. Props may be 4,096 bytes.
- `POST /v1/nodes/{id}/done`, `/wontdo` and `/reopen` change a Task's status.
  A replace and a restore do not.
- A date or time in props is a string: a date, a local time, or a moment in
  UTC. Techo never converts it.
- A replace with no `props` now keeps the node's props. It used to mean `{}`.
- Four codes: `props_too_large`, `not_a_task`, `wrong_status` and
  `status_fixed`.
- No migration: a Task made before reads as `TODO`.
- Dependencies: jsonparse and chez-uri, from the Akku index, are now the
  server's own. Both were already fetched.
- Tags: a node takes `tags`, at most 50, each kept in one form (`Work Space`
  is `work-space`); a replace with none keeps them. `GET /v1/nodes?tag=` lists
  the nodes that carry every tag named, `GET /v1/tags` the account's tags with
  their counts, and `POST /v1/tags/rename` and `/remove` change a tag on up to
  500 nodes a call, with no `If-Match` and no copy kept. The seventh
  migration adds them: run `techo migrate` with the server stopped.
- Search: `GET /v1/search?q=` finds your nodes by the words of their title,
  newest body, tags and a Contact's props, newest made first, each item with
  an `excerpt`: 240 characters of the body around the first match, or the
  body's opening when the body is over 16 KiB. It takes the list's
  `state`, `tag`, `parent` and paging, and a `kind`. `q` is Techo's own:
  every word required, `"a phrase"`, one `prefix*`; nothing in it is
  SQLite's syntax. A deleted node is gone from search at once.
- The eighth migration builds the search index: about 20 seconds for 200,000
  notes, and disk for the index and the `-wal`. Run `techo migrate` with the
  server stopped. Techo now needs SQLite 3.44 or later, with FTS5.
- `techo search rebuild` builds the index again. It may run beside the
  server. Run with the server stopped, it leaves no byte of a deleted node's
  words in the file, which a delete alone does not promise for the index.
- A tag's rename or removal stops before 500 nodes once their bodies pass
  1 MiB in all; `left` says to call again.
- The change feed: `GET /v1/changes?after=&limit=` lists every change to
  your nodes in order, each with the node as it is now (no body), and
  `GET /v1/changes/latest` says where the feed ends. A client keeps a copy
  by paging from its saved cursor. A cursor that no longer fits, as after a
  restore from backup, is a `410` `cursor_expired`. See `docs/api.md`.
- The ninth migration: a link's type and target in the log of changes. Run
  `techo migrate` with the server stopped. Links made before show in the
  feed with `link: null`.
- `techo backup PATH`: copies the database to one file while the server
  runs. `--scrub` leaves deleted nodes' words out of the copy.
- `techo restore FILE`: puts a backup in place with the server stopped, and
  keeps the old database beside it. See `docs/running.md`.
- Every command that opens the database locks its directory while it runs,
  so a restore and a server (or a backup, or a migrate) never run on one
  database together. Keep one database in a directory.
- `techo restore` refuses while another program has the database open,
  and names its process id.
- Every command refuses a `TECHO_DB_PATH` that is a link to nothing.
  `migrate` used to make the database where the link pointed.
- The tenth migration: a restore mark for each database file. Run
  `techo migrate` with the server stopped.
- `techo health`: asks the running server's `/health`, for a health check
  where there is no `curl`. `ok` and exit 0 when it answers; one line and
  exit 1 when it does not; exit 2 on an address setting the server would
  refuse.
- A Docker image, built by `make image` with Guix: Techo compiled to one
  file, run as user 10001 under `tini`, the database on a volume at
  `/data`, a health check built in. `make check-image` tests it.
  `docs/running.md` has "Run it in Docker". A container needs 256 MiB.
  A built one is at `ghcr.io/kiyomi-computation-systems/techo:0.0.0`.
- `make program` compiles Techo to one file, the same bytes every time;
  `make check-program` holds that, in CI too.
- `techo user add` and `user password` at a terminal with no `stty` now
  print one line, not `stty`'s own as well.
- Request IDs: a write may carry `Techo-Request-Id`, a UUID. Sent again, it
  is replayed (`200`, `Techo-Replayed: true`, the feed's item), not
  repeated. Thirteen routes take it and echo it; `move-children` and a
  tag's rename and removal refuse it. `GET /v1/requests/{id}` asks what
  became of an ID. A feed item has `request`. New codes:
  `request_id_reused` (409), `unknown_request` (404). See "Request IDs" in
  `docs/api.md`.
- The eleventh migration: `changes.request` and its index. Run
  `techo migrate`.
- `make request-traces` writes the request model's traces as JSON.
- The restore mark on writes: answers about nodes, links, tags, changes
  and requests carry `Techo-Mark`, and a write may send it back. A mark
  that is not the database's is refused, `restored` (412), and nothing is
  written: after a restore from a backup a held revision can no longer
  land on another device's edit. See "The restore mark" in `docs/api.md`.
- `POST /v1/tags/normalise` answers what each sent tag would be stored
  as, or `null` for one Techo refuses, and stores nothing.
- `docs/openapi.yaml`: an OpenAPI 3.1 description of every route, for
  tools. It is made from data by `make openapi` and held to the server
  by tests. The guide stays the contract.

### Changed

- A feed cursor is 64 characters, was 48. After `techo restore`, every
  cursor gets a `410`, so no client keeps what the server lost. A cursor
  saved before this release gets one `410`, once.
- `migrate` and `serve` say when a file is a copy that did not finish,
  where they used to advise opening it with `sqlite3`, which emptied it.
- A read is stopped when its request passes the 10 second timeout (`504`) or
  its client hangs up, so it no longer holds a read thread to its end. A
  write is never stopped.
- The request log's `address` is the client's address behind proxies, when
  `TECHO_BEHIND_PROXY` finds one in `X-Forwarded-For`. It was always whoever
  connected.
- The request log's `account` now shows on a 500 or 504 when the key had been
  checked. A login's line shows it only when the password matched.
- The 404 for an unknown route was `{"error":"not_found"}`. It is now in the
  error format.
- Dependencies: chez-sodium and unique-id as git submodules. Techo now needs
  libsodium, 1.0.18 or later, on the machine.
- `make submodules` checks out each submodule at its pin, for a fresh clone.
- `make deps` stops when a submodule's files are not at its pin, as after a
  `git pull` that moved one, and says to run `make submodules`.
- `make check-makefile` holds the Makefile's own promises: `submodules`, the
  hint `deps` gives, the rename `deps` uses, and `clean`.
- The Makefile runs on macOS for development: `deps` no longer needs GNU's
  `mv -T` or `ln -sT`. Tested by hand there, not in CI. `make test` needs
  `timeout` or Homebrew's `gtimeout`, and chez-sodium needs
  `CHEZ_SODIUM_LIBRARY` set to libsodium's path.
- `make clean` removes a read-only directory under `build/`.
- The database doorway: one thread writes and `TECHO_DB_READERS` threads read
  (default 2), so a slow write will not hold up a read or `/health`. No
  route uses the database yet.
- `techo serve` refuses a database file it may not write, and exits 1 on a
  port in use (it was 255).
- `techo serve` closes the database when it stops, readers first.
- A server whose database was migrated under it answers 503 to database
  requests and says why once. `docs/running.md` has an "Upgrading" section.

### Changed

- circuit moves to b7e6f95, which adds its worker.
