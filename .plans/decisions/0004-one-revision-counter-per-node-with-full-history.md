# 0004: A node has one revision counter, which is its ETag, and every write keeps a snapshot

Date: 2026-11-22
Status: accepted (owner, 2026-11-22, in the planning discussion)
Plan: [the outline](../outline.md) §4

## Context

- Several devices edit the same notes, some of them offline.
- A buggy client with a valid `If-Match` can overwrite a note with garbage. With only a
  counter, that note is then lost on every device.
- Two counters, one for content and one for placement, would spare a false conflict
  between an offline edit and a move, at the price of two ETags per node.

## Decision

1. **One integer revision per node.** Any change bumps it: content, props, tags, a
   move.
2. **It is the node's ETag.** A write must carry `If-Match`. A stale one answers 412, a
   missing one 428.
3. **Every write appends a full snapshot** of title, body, props and tags to an
   append-only table. No deltas.
4. **A restore writes a new revision** copied from an old one. History is never
   rewritten.
5. **Everything is kept in v1.** Purging a trashed node deletes its history.
6. **A per-owner sequence orders every change,** so a client can ask what changed
   since a cursor. A delete leaves a tombstone.
7. **Ids are UUIDs the client generates,** version 7, so a create can be retried and
   an offline client can make nodes.

## Consequences

- An offline body edit conflicts with a move made elsewhere. The client refetches and
  retries. Accepted.
- Storage grows with every write. A retention setting is future work.
- Open: whether the server refuses an id that is not version 7, and whether ids are
  stored as blobs or text.

## Amendment, 2026-11-25: what slice 4 decided

Status: accepted (owner, 2026-11-25, as slice 4's D2, D3, D4, D9 and D11)
Plan: [slice 4](../2026-11-25-slice-4-nodes.md)

1. **An id must be a UUID of version 7.** Any other is refused. The id's time is
   not checked against the server's clock. This closes the record's open question.
2. **A node is made by `PUT` to its id with `If-None-Match: *`,** and answers 412
   when the id is in use. So "a write must carry `If-Match`" reads: a write carries
   `If-Match`, or `If-None-Match: *` to make the node. With neither it is 428.
3. **The ETag is the revision in quotes.** `If-Match` is accepted only as one such
   tag. `*`, a list and a weak tag are refused: `If-Match: *` would overwrite
   whatever is there.
4. **A replace sends the whole content.** There is no `PATCH`. Every accepted write
   is a new revision, the same content too.
5. **The versioned write is a table** (ADR-0007):
   [machines/write.md](../machines/write.md).
6. **A snapshot also holds the content type and the author.** Tags and the parent
   join it with the slices that bring them.
7. **A body is kept once, in its snapshot.** A node's row holds no body: its body
   is the snapshot at its revision. Read with 100 bodies of 1 MiB, a column behind
   the body cost 17 ms a list and under 1 ms without one.
8. **A node has an integer key beside its id,** which never leaves the database.
   A search index points at a row by number, and SQLite may renumber a table that
   has no integer key when it is vacuumed.
9. **A body may be 1 MiB,** a title 1,000 characters, a request 2 MiB. The cap is
   "for now" (owner): a larger one wants the key checked before the body is read.

**Consequences**

- Reading a node is two lookups.
- Slice 7's search index is built over a view of each node and its newest
  snapshot, with its trigger on `revisions`. Probed, not measured at size.
- A node written 2^53 times can never be written again: no `If-Match` names its
  next revision. Not guarded.
- The lifecycle (archive, trash, purge) is slice 4b.

## Amendment, 2026-11-25: a state change, and a purge

Status: accepted (owner, 2026-11-25: "i approve L1 - 10"; L11 on 2026-11-26)
Plan: [slice 4b](../2026-11-25-slice-4b-node-lifecycle.md)

1. **A state change bumps the revision and writes no snapshot.** Archive,
   unarchive, trash, untrash and purge each take the owner's next sequence
   number. So "every write appends a full snapshot" reads: every write of
   content does.
2. **A node's body is its newest snapshot's,** not the snapshot at its revision.
   This replaces point 7's second sentence above.
3. **A purge deletes the node's snapshots and empties its row,** in one
   transaction. It is the one thing that removes history. The row stays, so the
   id is never used again by anyone, and the integer key is never reused.
4. **A purge's change row is the tombstone.** No change row for the node follows
   it.

**Consequences**

- A node's revisions list has gaps where its state changed. The feed has every
  number.
- A purge writes every freed page as zeros: about 2 ms a MiB of history, with
  the writer held. Through the real route: 0.45 s for 200 MiB and 0.73 s for
  400 MiB on a quiet disk, 1.4 s for 200 MiB on a busy one. Accepted (L11).
  Nothing caps a node's history: past the 10 s deadline (about 4.5 GiB quiet,
  1.5 GiB busy) the purge answers 504 while its job runs on.
- `open-techo-db` turns `secure_delete` on itself, so the zeros do not depend on
  how SQLite was built. The purged text can stay in the `-wal` until the next
  write. The file does not shrink.
- Reads are not held: 3 ms at worst during a 200 MiB purge.
- A purge leaves the row's times, the earlier change rows, and backups.

## Amendment, 2026-11-26: a move

Status: accepted (owner, 2026-11-26, as slice 5a's T4 and T7)
Plan: [slice 5a](../2026-11-26-slice-5a-tree.md)

1. **A move bumps the revision and writes no snapshot,** as a state change. A
   snapshot holds no parent, so a restore never undoes a move. This replaces
   "the parent joins it" in the first amendment's point 6.
2. **A bulk move moves a node's children without their own `If-Match`.** It is
   the one write that is: the request carries the node's revision, which the
   move does not change. It loses no content. A moved child's pending write
   meets a 412.

## Amendment, 2026-11-26: a link is no write to a node

Status: accepted (owner, 2026-11-26, as slice 5b's K4 and K5)
Plan: [slice 5b](../2026-11-26-slice-5b-links.md)

1. **A link made or removed changes neither node.** No revision is bumped, no
   snapshot written, and the request carries no `If-Match`. This is the second
   exception to "every write carries `If-Match`", after a bulk move's children.
   A link is there or not, so two devices cannot conflict over one.
2. **Its cost:** a restore brings back no old links, and a node's `ETag` says
   nothing of its links.
3. **Each link made or removed writes one change row on the source,** `link` or
   `unlink`, at the source's present revision. So two rows of a node can carry
   one revision. The row names no target; slice 8 decides what the feed says.
4. **A purge writes its own row only,** however many links it removes: no row
   on the nodes at their other ends. A purge's row means every link of the
   node is gone.
5. **A purge of a node with 181,667 links held the writer 0.6 s** and grew the
   `-wal` to 70 MB, cut to 16 MiB at the next commit. Accepted, as a large
   history's purge is.

## Amendment, 2026-11-27: props in a write

Status: accepted (owner, 2026-11-27, as slice 6's P7, P10, P11 and P14)
Plan: [slice 6](../2026-11-27-slice-6-kinds-and-props.md)

1. **A replace with no `props` keeps the stored props.** `{}` clears them.
   This narrows "a replace sends the whole content": title, body and content
   type are still required.
2. **A Task's `status` and `closed` are changed by no replace and no
   restore.** A replace may send them back as read. A restore copies the rest
   of the old props and keeps the two.
3. **A transition is a write of content:** the revision goes up by one, and a
   snapshot is appended with the body copied. Its change row's op is `done`,
   `wontdo` or `reopen`.
4. **A create may give a finished Task's `closed`,** for an import. Otherwise
   the server sets it.

## Amendment, 2026-11-27: tags in a write, and a rename with no snapshot

Status: accepted (owner, 2026-11-27, as slice 7a's G1, G2, G8 and H5)
Plan: [slice 7a](../2026-11-27-slice-7a-tags.md)

1. **A node's tags are part of its content.** A replace with no `tags` keeps
   them, and `[]` clears them. Every snapshot holds the tags as they then
   were, and a restore brings a snapshot's tags back.
2. **A rename or a removal of a tag is the second write with no `If-Match`,**
   after a bulk move's children. It names no one node.
3. **It bumps each node's revision and writes no snapshot,** as a move does.
   So "a change of content appends a snapshot" has one exception, and a
   node's tags are its rows in `node_tags`, not its newest snapshot's. The
   two agree after every write of content.
4. **Its cost:** a restore of a revision from before brings the old tag back
   to that node, and a device with an unsent edit to a renamed node gets a
   412.
5. **`revisions.tags` is behind `body`,** added by `ALTER TABLE`. This is the
   one large column that is not its table's last. The column behind it is
   read only with the body: 0.015 ms more behind 1 MiB.

## Amendment, 2026-11-28: the search index

Status: accepted (owner, 2026-11-28, as slice 7b's R2, R3, R7 and H5)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **No trigger keeps the index.** The store forgets a node before a change
   and learns it after, in the change's transaction. This replaces "with its
   trigger on `revisions`" above.
2. **The index's rowid is `nodes.num`.** It stays inside the database.
3. **A purge also forgets the node and sets `nodes.words` to `''`.**
4. **Purged words are gone from search at once.** Their bytes may stay in
   the index's pages until `techo search rebuild`, and in the `-wal` until a
   checkpoint. The promise that no byte remains holds for a rebuild run with
   the server stopped.
5. **A rename or removal step stops at 500 nodes or 1 MiB of newest bodies,**
   whichever comes first, and always takes one node. It reads each body to
   index it again.

**Consequences**

- A step of 500 small nodes holds the writer about 155 ms, against 43 to 68
  without the index. The cap is not in the API, so it can drop.
- A replace of a 690 KiB body: 77 ms, against 24.

## Amendment, 2026-11-29: the feed

Status: accepted (owner, 2026-11-29, as slice 8's F2 to F4, F6 to F8, E1 and E4)
Plan: [slice 8](../2026-11-29-slice-8-change-feed.md)

1. **The feed answers every change row of the account,** in `seq` order,
   whatever the node's state. No row is ever deleted: a later trim needs a
   new record, and would end a first sync by replay from the start.
2. **An item carries the node as it is now,** not as it was at the change,
   with the revision of its newest snapshot. A purged node's items, its
   earlier ones too, carry no node.
3. **A link's row names its target and type** (migration 9). This settles
   point 3 of the links amendment. Rows written before it name neither. The
   other end of a link still gets no row, at a link, an unlink or a purge.
4. **A cursor is an opaque string** holding where to resume, the newest `seq`
   its page saw, and a digest of that newest row. A cursor whose newest row
   is gone or is another row is expired: the server lost a change the page
   showed, as after a restore from a backup.
5. **A purge leaves the node's earlier change rows,** each an op and a time,
   and its id where another node's link row names it.

**Consequences**

- A page costs 1.2 to 1.6 ms for 100 items at 5 million rows.
- A change row costs 60.5 bytes, 58 MiB a million, kept for good.
- A restore is not always seen: a backup taken between a page and the
  fetches that follow it leaves the cursor valid (3 runs in 4,000 in the
  plan review's model).

## Amendment, 2026-11-30: the restore mark

Status: accepted (owner, 2026-11-29 as slice 9a's B4, 2026-11-30 as R2, R3, R5 and R7)
Plan: [slice 9a](../2026-11-29-slice-9a-backup-and-restore.md)

1. **Every database file has a restore mark:** one random number, 1 to
   2^63 - 1, in the one-row table `restores` (migration 10). The migration
   seeds a random one. `techo restore` and `techo backup` each write a new
   one into the file they make.
2. **A cursor is 64 hex digits** and carries the mark as its fourth part. A
   cursor whose mark is not the file's is expired. So after `techo restore`,
   or a `techo backup` file put back by hand once, every cursor gets a
   `410`. This closes the restore windows of the feed amendment's last
   consequence, for a restore by either command. The same backup file put
   back by hand twice keeps one mark, so a cursor from after the first time
   passes the mark's check after the second: only `techo restore` writes a
   new mark each time.
3. **The zero cursor carries the mark too,** and expires as any other. A
   request with no `after` never expires.
4. **A cursor of slice 8,** 48 hex digits, gets a `410`, so its client syncs
   again once. The key is checked first.
5. **The digest covers the whole change row:** seq, created, node,
   revision, then op, type and target. Each of the last three is one byte
   255 for NULL, or its length in one byte (at most 254) and its bytes. The
   store refuses a longer type.

**Consequences**

- A restore that lost nothing still makes every client sync again. So does
  moving a database to another machine.
- A file swapped in by a raw copy of the live file keeps its mark. The
  digest still catches what it caught before.
- The mark's read is one more statement in the feed's job: 5 µs.

## Amendment, 2026-12-01: a change row may carry a request ID

Status: accepted (owner, 2026-11-30 and 2026-12-01, as slice 10's J1 to J7 and K1 to K12)
Plan: [slice 10](../2026-11-30-slice-10-request-id.md)

1. **`changes.request` holds the 16 bytes of the request's ID,** or NULL
   (migration 11), unique in an account where there is one.
2. **It is written by an `UPDATE` of the row the job just made,** in the
   job's transaction: the only `UPDATE` on `changes`. No row is deleted,
   as before.
3. **A row's digest covers the ID only where there is one,** so a cursor
   made before the migration stays good.
4. **A route that takes the header writes at most one change row,** on the
   node its path names (a link's: its source).

## Amendment, 2026-12-03: a revision is true within one history

- **A restore starts another history of the file, and revision numbers
  are used again.** A revision is to be read together with the restore
  mark of the answer it came in (ADR-0015).
- **A write may carry that mark, and one that is not the file's is
  refused** before the node's revision is compared.
- **A cursor's last 16 digits are the mark's text,** `mark->string`'s.
