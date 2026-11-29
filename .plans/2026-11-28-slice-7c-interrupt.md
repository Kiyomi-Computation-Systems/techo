# Slice 7c: stopping a read at its deadline

Date: 2026-11-28
Status: planned and reviewed 2026-11-29 (the last section: where it and the
text above disagree, the review wins); built 2026-11-29 ("The build", at the end). The owner decided O1 and O2 on
2026-11-28, D1 to D6 and E1 to E4 on 2026-11-29 (below and in the review).
Nothing is open. It follows
[7b](2026-11-27-slice-7b-search.md), merged as #24.
Records: ADR-0013 (the doorway; point 14 left this open), ADR-0007 (tables),
ADR-0002 (the excerpt). Measurements:
[the spike](research/2026-11-28-slice-7c-interrupt.md), both parts.

## What this slice does

Today a slow read holds a reader thread until it ends, even after its client
has had a 504 or hung up. This slice stops it. No client sees a new answer.

## Decided (the owner, 2026-11-28)

| | Question | Ruling |
|---|---|---|
| O1 | Are writes interrupted? | No. Writes are left alone. |
| O2 | Does the 16-word cap stay? | Yes. |

Decided 2026-11-29, after the measurements:

| | Question | Ruling |
|---|---|---|
| D1 | Which deadline stops a read? | The request's single 10 s. No second clock. |
| D2 | Does a client's close stop the read too? | Yes. |
| D3 | A lost interrupt | A watchdog thread interrupts until the job is done. |
| D4 | The excerpt | The passage around the first match, for a body of at most 16 KiB. Otherwise the opening, as now. |
| D5 | The one-prefix limit | It stays. |
| D6 | Where the two predicates come from | `(circuit http-server)`, which already exports `deadline-passed?` and `client-closed?` (checked in the pinned circuit, lines 60 and 80). The owner asked for an issue on circuit; none is needed, and none was filed. |

## The design

Measured in the spike's prototype: `proto-min` is the cell without the
watchdog (88 lines added to `(techo doorway)`); the watchdog was measured
only in `proto`, variant `fixed-watchdog`, whose probe knobs stay out of the
product.

1. **A cell for each read.** `db-read` makes it: a mutex, a state (waiting,
   running, done), the connection while running, and a cancelled flag.
2. **The reader's thread marks it.** Running, with its connection, just
   before the job; done as the job ends, on every way out, **before the
   table's ROLLBACK**.
3. **The handler cancels it.** When a deadline's raise or a client's close
   passes through
   `worker-call`, the handler takes the mutex, sets cancelled in every state,
   and interrupts the connection only while the state is running. Then it
   passes the raise on unchanged.
4. **A cancelled job stops.** It is refused at its start, and the handle
   refuses its next call.
5. **The transition table does not change.** An interrupt in BEGIN, the
   version read, the key check or the job is a raise the table already rolls
   back (probed at each step). The cell is new state, so it gets its own
   small table and pure step function (ADR-0007).
6. **Writes carry no cell.**

Two rules come from traps the spike hit (both in [traps.md](traps.md)):

- Nothing interrupts after done. An interrupt in the read's own ROLLBACK
  closes that reader until a restart.
- One interrupt can be lost, so a watchdog repeats it (D3).

7. **The watchdog.** A cancel that finds the cell running starts a thread
   that, each millisecond, takes the mutex and interrupts again while the
   state is still running. It ends at done. One thread for each stopped read.

## What it bounds, and what it does not

- A word or phrase search stops within 0.3 ms of the interrupt, measured
  with the opening excerpt. With `highlight` the build review measured 5 ms
  at p99 and 8.6 ms at most.
- A prefix search stops within 139 ms at 50,000 notes and 444 ms at 200,000.
  That stretch is inside FTS5 and grows with the server's data, every
  account's (the review, below).
- It frees a reader at the deadline, or at once when the client hangs up. At 200,000 notes the slowest
  search inside the caps takes 3.4 s, under the 10 s deadline, so there the
  interrupt cuts nothing: what holds readers is the prefix's own cost.

## The decisions' evidence

### D1: the deadline (decided: 10 s)

- Inside the caps, the slowest search is 0.8 s at 50,000 notes and 3.4 s at
  200,000. A deadline of 2 s would refuse `ba*` at 200,000 notes every time.
- With two readers both held at 200,000 notes, a fast read waits 2.6 s under
  a 10 s or 5 s deadline, 1.8 s under 2 s, 0.8 s under 1 s.
- In a flood of four clients, a fast read's median wait is 4.5 s today,
  1.1 s under 2 s. The searches all get 504.
- So a short deadline trades honest broad searches for other requests' wait.
  At 50,000 notes nothing inside the caps comes near any of these deadlines.
- (a) adds no number and no second clock. What it gains is the cases over
  10 s: none inside the caps today, and whatever a later slice adds.

### D2: a client's close (decided: yes)

- The close reaches the handler in about 2 ms. Then the read stops in 1 ms
  (266 ms for a prefix at 200,000 notes).
- Today the read runs on: 0.5 s at 50,000 notes, 2.6 s at 200,000, a reader
  held for nobody.
- This is where the slice pays most: a client that searches as its user
  types can drop each stale request and free the reader at once.
- It costs no code beyond one more predicate.

### D3: a lost interrupt (decided: the watchdog)

- SQLite clears the flag as a statement starts. From the handle's check to
  that clear is 155 µs before the search statement (29 µs on 3.45.1).
- A deadline landing there lets the statement run whole. It happened to 58
  of 8,636 deadlines on a 14 ms read. On a real slow read the chance is the
  window over the read's length, about 1 in 20,000 for 3 s.
- **What a slip costs:** the read runs to its end, as every read does today,
  bounded by the caps (3.4 s at 200,000 notes). Its answer is dropped.
- **(a) Accept it.** No thread. The promise becomes "nearly always".
- **(b) A watchdog** interrupts every millisecond until the cell says done.
  Measured: 0 slips, one thread per stopped read, one wake-up at the median,
  no effect on a fast read beside it. Its risk is the ROLLBACK trap: it must
  stop at done, under the mutex. The prototype holds that: no connection
  closed in any trial run.
- Under D2 a close can land at any moment of a short read, so slips are
  commoner there than under a deadline, but a short read costs little.

### D4: the excerpt (decided: 16 KiB)

- An interrupt does not stop `snippet` or `highlight` inside one row. So the
  excerpt needs its own bound: a cap on the body's size.
- `highlight` gives the passage around the first match in the body, 240
  characters starting 80 before it. No match in the body, or a body over the
  cap, gives the opening as now.
- A page of 101 worst-case bodies: 0.4 s at 16 KiB, 1.3 s at 32 KiB, 5 s at
  64 KiB. Today's opening is under 30 ms. Ordinary notes cost far less.
- Each result also costs FTS5 one read of the view's whole row.
- A client cannot tell from the member which kind it got.

### D5: the one-prefix limit (decided: it stays)

- I said the limit could go once a read is stopped. The measurements say
  otherwise: the interrupt frees a reader only at the deadline.
- Ten distinct prefixes are 4.2 s at 200,000 notes. Ten spellings of one
  prefix are 27.4 s, held for the full 10 s before the cut.
- Lifting it safely wants prefixes folded as the tokenizer folds them, or a
  prefix index. Neither is this slice.

## Tasks

| # | Task | Files |
|---|---|---|
| 0 | Amend ADR-0013 and ADR-0002; the constraints | `.plans/` |
| 1 | The cell's table and step function, pure, with its suite and its diagram | new `src/techo/read-cell.sls`, `tests/test-read-cell.sps`, `scripts/render-machines.sps`, `Makefile`, `.plans/machines/` |
| 2 | The doorway carries the cell; cancel on a deadline or a close; the watchdog; the model-based test | `src/techo/doorway.sls`, `tests/test-doorway.sps`, `tests/doorway-child.sps`, `tests/test-app.sps` |
| 3 | The excerpt | `src/techo/node-store.sls`, `src/techo/search.sls`, their suites, `tests/nodes-model.sls` |
| 4 | The guide and the changelog | `docs/`, `CHANGELOG.md` |

Task 1 comes first. Tasks 2 and 3 touch different files and can run side by
side. The suites
must hold, each watched failing:

- a cancelled read is stopped and its connection serves the next read;
- an interrupt never reaches another job (the spike's detector, with both
  planted bugs as mutants);
- no interrupt lands after done (a non-stop canceller closes no connection);
- a deadline before the job starts refuses the job;
- a write's path is unchanged.

## Not in this slice

Interrupting writes. A prefix index. Folding `q`. A log line for a stopped
read (the 504's line is unchanged). Checking SQLite's version at start.

## The review (2026-11-29)

An Opus reviewer, read-only, attacked the plan and the prototype. No blocker.
Its probes are in `build/review-7c/` (not kept). The foreman reran the
cross-account and fork probes.

### What held

- **The concurrency core.** 18,000 more trials: 0 wrong-job hits, 0 closed
  connections. A real server for 60 s under searches hung up at random
  moments (782 of 1,114) with fast reads beside them: no 500, no 503, and
  every reader answered afterwards. A planted watchdog that outlives its
  read gave 2,181 answers of 500, so that test can fail.
- **The handler's order.** Circuit's own handler runs first and abandons the
  ticket; then the doorway's. Other raises pass without a cancel.
- **What a stopped read leaves:** no statement on its row, no partial answer,
  nothing written when a write's key check is stopped, the log line as it was.
- **The read table needs no new row.** A refusal is a raise the table already
  rolls back.

### What changes in the plan

1. **A prefix's cost follows the whole server's data, not the account's.**
   An account of 1,001 notes pays the same 0.69 s as one of 50,001 on the
   same file, and 2.7 s on the 200,000-note file: the owner is a filter
   inside one shared index. This was true in slice 7b. `docs/api.md` ("On a
   large account") is wrong and task 4 corrects it.
2. **The interrupt is made inside the mutex; the watchdog's thread is
   started outside it.** Circuit's worker performs effects after its lock,
   and copying that here is the after-done bug.
3. **A failed thread start must not turn the 504 into a 500.** `fork-thread`
   raised at a thread limit (probed). Guard it and rely on the one interrupt
   already sent. A test holds it.
4. **ADR-0007 asks for three layers, and the cell gets all three:** the pure
   table with its suite, a diagram from `make machines`, and a model-based
   test that runs random events against the real shell with a stand-in
   interrupter.
5. **Where things live.** The cell's table and step function are pure, in
   `(techo read-cell)`. Its shell (the mutex, the interrupt, the watchdog) is
   in `(techo doorway)`. A test reaches it through arguments, never through
   a global. An import test holds that only the doorway can cancel.
6. **The handle looks for a dead handle first,** then for cancelled.
7. **`&db-cancelled` reaching a handler is a 500,** as any stray raise is. It
   cannot happen while circuit's handler is the inner one.
8. **Tests.**
   - No cancel can be tested on the doubles: a double's job blocks the
     loop's thread. They need real workers (`tests/doorway-child.sps`).
   - The slow read is a recursive count bounded at a few seconds. A broken
     build fails by waiting, and no test sleeps.
   - "Forgot the mutex" passed the spike's detector unless a 2 ms pause was
     planted (0 hits of 2,000 without it). So that test is one fixed
     interleaving, with the pause given as an argument.
   - Added: the watchdog ends; a failed thread start still answers 504; the
     server stops while a read is being stopped; a close while the job is
     queued; a deadline and a close during a write's key check; the log line.
   - `tests/test-node-store.sps` forbids `highlight(` today; that test
     changes to forbid `snippet(` and `bm25(` only.
   - The end-to-end slow read is at the doorway's level. The integration
     suite covers the excerpt, not a slow search.
9. **"No client sees a new answer" is false under D4:** an excerpt changes for
   every result whose body holds a match. The changelog and the guide say so.
10. **Task 0's records:** ADR-0013 (the cell; "the one value a job shares" is
    now two); ADR-0002 (the excerpt; "one prefix until slice 7c" has no end
    date now); the constraints (an interrupt is for a read, under the cell's
    mutex, only while it runs; never a write; the Search bullets); traps (the
    `snippet` rule names `highlight` and its cap); the ledger.
11. **Task 4's pages:** `docs/api.md` (the excerpt, the prefix's cost),
    `docs/running.md` (the 504 row, `TECHO_DB_READERS`).

### The excerpt's details (E1 to E4; the owner took each recommendation, 2026-11-29)

| | Question | Options | Decided |
|---|---|---|---|
| E1 | A match near the body's end gave 89 to 114 characters | (a) move the window back to fill 240; (b) short excerpts | (a) |
| E2 | The excerpt can start in the middle of a character with marks | (a) accept and say so; (b) snap to a boundary | (a) |
| E3 | What the 16 KiB counts | (a) bytes, which is what bounds the cost; (b) characters | (a) |
| E4 | A body holding U+0001, the mark used to find the match | (a) such a body gets its opening; (b) accept a misplaced excerpt | (a) |

Measured for D4: an ordinary page of 101 results costs 1.0 to 1.6 ms more
(2.0 ms to 3.6 ms for a common word). The worst page at 16 KiB is 0.35 to
0.49 s, phrases included.

### Not checked by anyone

A real English corpus; macOS; more than two readers; a full queue; a reset
connection or a proxy; timing on a slow CI runner.

## The build (2026-11-29)

Tasks 0 to 4 are built. CI and a Mac run (45 of 45 suites each; the doorway
suite ten more times on the Mac) passed at `01c3f60`.

**Changed from the plan:**

- `tests/doorway-child.sps` takes `CHILD_NO_COLLECT=1` for the suite's count
  of read threads: Chez's collector starts threads of its own (traps.md).
- The seams are `make-db-cell`'s three arguments (interrupter, thread
  starter, pause) and `db-read`'s cell maker. `db-cell-step!` is the one
  procedure that takes a transition.

**The build's review** (read-only, Opus) found no blocker. Fixed: the
non-stop canceller test failed every time on one CPU, so each job now also
cancels its own cell; two read-cell tests that could not fail are gone; a
constraint, a trap's rule and the guide's wording.

**Listed in the review above, not built:**

- A test of a close while the read is queued. The deadline's version exists,
  and circuit removes a queued ticket the same way for both.
- A test of the log line. No log line changed.
- The "interrupt never reaches another job" detector as a product-level
  suite. Unit tests hold it; the review's probe saw 0 hits in 400, and 300
  in 400 on a planted bug.

**Known, left:**

- No test holds the watchdog's default 1 ms pause: a watchdog that spins
  passes every suite.
- "A thread starter that raises" rests on a 20 ms nap being long enough for
  the reader to reach its statement.
- `running?` in `job-perform!` is set after the start step. An asynchronous
  raise between the two would leave the cell running. The product has none.
- One CPU: the non-stop canceller cannot catch a finish after the ROLLBACK
  there. The cell's unit tests do.
