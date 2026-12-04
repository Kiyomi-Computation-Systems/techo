# 0015: A write may carry the restore mark, and a wrong one is refused

Date: 2026-12-03
Status: accepted (owner, 2026-12-02 and 2026-12-03, answering the slice 11
plan's N1 to N10)
Plan: [the slice 11 plan](../2026-12-02-slice-11-restore-mark-on-writes.md)

## Context

- **A revision number is true only inside one history of the file.**
  `techo restore` starts another, and the numbers are used again
  (ADR-0004). `If-Match: "2"` then matches a different revision 2.
- **So a write could land on another device's edit, unseen.** A client
  holding a revision from before the restore sends it; another device has
  written since; the write matches and answers a plain `200`. The feed's
  `410` only tells a client that reads the feed first.
- **The client could not work around it** (techo.el's slice 0h, question
  5). The model reaches it in nine steps with one restore; the routes
  suite reproduces it on today's routes.
- **The file already has a mark** that a restore changes (slice 9a,
  ADR-0004 amended 2026-11-30), carried inside every cursor.

## Decision

1. **The server shows the mark:** `Techo-Mark`, 16 lower-case hex digits,
   on every answer a node-routes job leads to, whatever its status, the
   request lookup's too (N6, N8). Not on a `401`, an answer made before a
   job, the stack's `500`, `503` and `504`, login, keys, account or
   health.
2. **The mark is read in the same job as the answer's data,** once, first.
   Never in a second job, never kept across jobs.
3. **A write may send it** (N1, N2): optional, on all sixteen write routes,
   the three bulk ones too (N4). A bad shape or the header twice is a
   `400` before any job.
4. **A mark that is not the file's is `412` `restored`** (N3): nothing
   written, no request ID kept. The answer carries the file's mark and the
   request ID's echo.
5. **The order in the write's job:** the key, the request ID, the mark, the
   node (N5). A copy of a write that landed is replayed whatever mark it
   sends, and an ID on another change is `request_id_reused` whatever mark
   it sends. The mark is no part of what makes two sends one request.
6. **A read ignores a sent mark.**
7. **The client's rules** (the guide's, and the reference client's): keep
   the mark with each revision; send a revision only with the mark it was
   read with; an answer showing another mark means a restore, sync again;
   read a node again before writing it; **an answer settles a request
   only when it shows the mark the request is judged under** (N9): the
   mark it was sent with, or, after a sync, the mark the sync read; and
   **after a sync a request sent with another mark is held back until the
   file now serving settles it,** by such an answer or by the lookup,
   before it is sent again or merged (N10). A backup can hold the client's
   own write.
8. **No migration.** The mark is migration 10's.

## Consequences

- **The request machine has three more events and one more command**
  (ADR-0007, amended): `mark-absent`, `mark-same`, `mark-other`;
  `refuse-restored`. A write with no request ID is judged as one whose ID
  is unused.
- **A plan may answer the refusals its own job raises** (ADR-0006,
  amended), so a job's `404`, `409` and `412` can carry what the job read.
- **Every node-routes job does one more one-row read.** Measured: no
  difference above the noise on 2,000 reads and 2,000 replaces.
- **The protocol model holds the mark,** with one restore, to the start
  or to a backup taken at any step: four wrong servers and eight wrong
  clients it must break, and the limit that a client
  sending no mark still loses the write. Properties S2m, S4m, S6, S6k and
  R2 are new; S2 and S4 cannot hold across a restore and still run where
  there is none.
- **Not covered:** a client that sends no mark; a Techo from before the
  mark; a file put back by hand: one `techo backup` did not
  make keeps its mark, and a backup copy put back by hand twice, or a
  snapshot rolled back, shows one mark both times. `techo restore` marks
  the file afresh every time.

## Other ways, not taken

- **The mark inside the ETag:** breaks every client that sends `"7"`, and
  the guide builds `If-Match` from the JSON's `revision`.
- **The feed's cursor sent with a write:** ties a write to the feed, and
  is too coarse: a client that has synced again holds a fresh cursor and
  can still send an old edit's revision.
- **A restore raises every revision past any used:** rewrites the backup's
  history, and the restored file cannot know how far the lost one went.
