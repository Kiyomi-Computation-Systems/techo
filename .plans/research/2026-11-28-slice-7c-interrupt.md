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
