# Spike: interrupting a slow read (slice 7c)

Date: 2026-11-28
Status: done. It feeds slice 7c's plan; nothing here is decided.
Probes: [2026-11-28-slice-7c-interrupt/](2026-11-28-slice-7c-interrupt/)
(`intr.sps`, `hl.sps`, the helper `rv.sls`). Run on SQLite 3.53.1 and on
CI's 3.45.1, against the build review's 50,000-note file.

## The question

ADR-0013's point 14 left "interrupt a read at its deadline" open. Can Techo
do it with what it has, and what does it bound?

## What was found

1. **No sibling has to change.**
   - chez-sqlite3 0.1.1, the pinned release, has `interrupt-database!`. Any
     thread may call it.
   - circuit's `worker-call` passes a deadline or a client's close through
     the waiting handler as a raise (`deadline-passed?`, `client-closed?`).
     The doorway can catch it there, interrupt, and pass it on.
2. **An interrupt stops a scan of rows at once, and a broad prefix in about
   65 ms.**

   | Read | Alone | Stopped after the interrupt |
   |---|---|---|
   | recursive count to 10^9 | not run to its end | 0 ms |
   | eight 2-word phrases, trashed filter | 130 ms | 0 to 1 ms |
   | 2-letter prefix `ba*`, trashed filter | 700 ms | 58 to 67 ms |

   Both SQLite versions agree. The 65 ms is one stretch of FTS5 work that
   does not look at the flag. It was not measured at 200,000 notes.
3. **The connection is fine afterwards.** The transaction table rolls the
   read back, `in-transaction?` is false, and the next read on the same
   connection answers.
4. **An interrupt does not stop `snippet`.** One row of 65,400 bytes of
   `a ` ran its full 5.1 s (2.3 s on 3.45.1) and only then raised. SQLite
   looks at the flag between rows, not inside a function.
5. **`highlight` costs the square too, but 80 times less.**

   | Body of `a ` | `snippet` | `highlight` |
   |---|---|---|
   | 8 KB | 78 ms | 1 ms |
   | 16 KB | 306 ms | 4 ms |
   | 32 KB | 1225 ms | 17 ms |
   | 65 KB | 5101 ms | 66 ms |

   (3.53.1; 3.45.1 gives 35, 143, 563 and 2354 ms for `snippet`, and the
   same for `highlight`.) A body may be 1 MiB, where `highlight` would be
   about 17 s in one call.

## What it means for the plan

- **7c is one slice and can start now.** It changes `(techo doorway)` and
  the search statement, and no client sees a new answer: the handler has
  already answered 504 when the read is stopped.
- **The interrupt must hit the right job.** A reader thread runs job after
  job on one connection, so a late interrupt could stop the next request's
  read. A sketch: each `db-read` gets a cell under a mutex. The job marks
  it running with its connection and done at the end; the handler
  interrupts only while it says running.
- **An interrupt between two statements is lost** (chez-sqlite3's
  reference). The handle can refuse its next call once the cell says
  cancelled. A window of microseconds remains, where the flag is set just
  before a step starts. A read that slips through runs on, as every read
  does today.
- **A match excerpt needs its own bound, not the interrupt.** `snippet`
  stays out. `highlight` on a body of at most 64 KiB is at most 66 ms a
  row, and the interrupt works between rows. A bigger body gets its
  opening, as now.
- **The one-prefix limit (H2) can go** once a read is stopped at its
  deadline: its cost was the reason for it.

## Open questions for the plan

1. Which deadline stops a read: the request's 10 s, or a shorter one for a
   search?
2. Is a client's close a reason to interrupt too? It costs nothing more.
3. Are writes left alone? An interrupted write ends its transaction, and
   ADR-0013 only named reads.
4. The excerpt: the match's passage by `highlight` under a size cap, or
   stay with the opening.
5. Does the 16-word cap stay? It still bounds work that an interrupt only
   stops late.
6. Whether the microsecond window is accepted, or closed by a watchdog
   thread that interrupts again and again, as chez-sqlite3's reference
   shows.

## Part 2: the sketch prototyped and measured

Done by an agent on 2026-11-28 and rerun in part by the foreman (the step,
window, window-size, trial, cost and `highlight` probes all reproduced).
Probes and both prototypes: [part2/](2026-11-28-slice-7c-interrupt/part2/).
`proto-min/techo/doorway.sls` is the design worth reading: 88 lines added to
the doorway. Data: the 7b review's 50,000-note file, and one of 200,000 notes
filled the same way. Raw outputs stayed in `build/spike-7c/out/`, not kept.

### Costs inside today's caps (ms alone, SQLite 3.53.1; 3.45.1 is within 3%)

| Search | 50,000 notes | 200,000 notes |
|---|---|---|
| a word, 101 rows | 4 | 4 to 5 |
| a word behind a filter few pass | 14 | 57 |
| eight 2-word phrases, same filter | 130 | 530 |
| 2-letter prefix `ba*` | 690 to 700 | 2,700 to 2,780 |
| `ba*` and ten tags none shares | 835 | 3,370 |

With the one-prefix limit lifted, at 200,000 notes: ten distinct prefixes
4.2 s; ten spellings of one prefix (`ba*`, `Ba*`, `.ba*`: `q` is not folded,
so they are ten terms) 27.4 s.

### How soon an interrupt stops a read

- A word or a phrase: within 0.3 ms, at both sizes.
- A prefix has a stretch at its start that an interrupt does not cut: up to
  139 ms at 50,000 notes and 444 ms at 200,000. More prefix terms do not
  lengthen it.

### What a slow read costs the others

Two readers (the default), both held by `ba*` at 200,000 notes, a fast read
sent 0.2 s later:

| Deadline | Today | With the interrupt |
|---|---|---|
| 10 s or 5 s | fast read waits 2.6 s | the same: nothing is cut |
| 2 s | (not run) | waits 1.8 s; the searches get 504 |
| 1 s | the fast read itself gets 504 | waits 0.8 s; the searches get 504 |

A shorter deadline alone frees no reader today. In a 20 s flood of four
clients repeating `ba*`, a fast read waited 4.5 s at the median today, 1.1 s
with a 2 s deadline and 0.5 s with 1 s, where some fast reads got 504.

### A client's close

It reaches the waiting handler about 2 ms after the close. The prototype then
stops the read 1 ms later at 50,000 notes and 266 ms later at 200,000 (the
prefix stretch). Today the read runs on: 0.49 s and 2.57 s, a reader held.

### Lost interrupts: 10,000 deadlines at random moments, each variant

"Sketch" is part 1's design. "Fixed" also sets cancelled in every state and
refuses a cancelled job at its start. "Watchdog" interrupts again every
millisecond until the job is done.

| Read of 14 ms, one statement | Stopped | Ran to its end past the deadline |
|---|---|---|
| sketch | 8,490 | 92, by 15 ms (the whole statement) |
| fixed | 8,578 | 58, by 15 ms |
| fixed, with watchdog | 8,687 | 0 over 0.2 ms |

- **The window is 155 µs, not microseconds:** the time from the handle's
  check to SQLite clearing the flag, before the 31-parameter search statement
  on 3.53.1 (29 µs on 3.45.1; 8 µs before a short statement). A deadline
  landing in it lets that statement run whole.
- **Forced into the window before `ba*`:** without the watchdog the read ran
  its 700 ms; with it, stopped in 1.4 ms by the second interrupt.
- **Wrong-job hits: 0** in 160,800 control reads. The detector fired on two
  planted bugs (143 and 1,513 of 2,000).
- **The watchdog's cost:** one thread per stopped read, one wake-up at the
  median, up to 189 on a prefix. No effect on a fast read beside it (p50
  72 µs, p99 110 µs in every mode).

### The read table under an interrupt

Landing in BEGIN, the version read, the key check or the job's statement: the
job raises, the rollback succeeds, the connection is kept. **Landing in the
table's own ROLLBACK: the table closes the connection** (R15), and that
reader answers 503 until a restart. A non-stop interrupter closed 446 of
2,000 connections. So the cell says done before the ROLLBACK, and nothing
interrupts after done.

### An excerpt by `highlight`

`substr` of the body from 80 characters before the first match, 240 long; the
opening when the body has no match or is over a cap. Right for Japanese,
emoji, a phrase, a prefix, a match at either end. A page of 101 worst-case
bodies:

| Cap on the body | Page | Longest uncut stretch |
|---|---|---|
| 16 KiB | 0.35 to 0.48 s | 4.5 ms |
| 32 KiB | 1.2 to 1.4 s | 14 ms |
| 64 KiB | 4.9 to 5.5 s | 58 ms |

Today's opening costs 3 to 28 ms a page. `highlight` also makes FTS5 read the
view's whole row once for each result.

### Not measured

A real English corpus (this one has one broad prefix); more than two readers;
a full queue; a reset connection or a proxy; one long-lived watchdog thread;
where inside FTS5 the prefix stretch is spent.
