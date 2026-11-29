# The read-cell machine

Generated from the table in `src/techo/read-cell.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

One database read that another thread may cancel. Its phase is `waiting`,
`running` or `done`, and it is cancelled or not. A cancelled read stays
cancelled; the phase never goes back. An interrupt is commanded only while
`running`, and none after `done`.

Events: `start` (the reader is about to run the job), `finish` (the job
ended, any way), `cancel` (a deadline or a client's close), `tick` (the
watchdog's round) and `call` (the handle is about to run a statement).

```mermaid
stateDiagram-v2
    waiting --> running: start
    waiting-cancelled --> done-cancelled: start
    running --> done: finish
    running-cancelled --> done-cancelled: finish
    waiting --> waiting-cancelled: cancel
    waiting-cancelled --> waiting-cancelled: cancel, call
    running --> running-cancelled: cancel
    running-cancelled --> running-cancelled: cancel, tick, call
    done --> done-cancelled: cancel
    done-cancelled --> done-cancelled: cancel, tick, call
    done --> done: tick, call
    waiting --> waiting: call
    running --> running: call
```

## The answer each cell names

"no row" is a pair that cannot happen: the step raises.

| State | start | finish | cancel | tick | call |
|---|---|---|---|---|---|
| waiting | -> running, run | no row | -> waiting-cancelled, none | no row | allow |
| waiting-cancelled | -> done-cancelled, refuse | no row | none | no row | refuse |
| running | no row | -> done, none | -> running-cancelled, interrupt-and-watch | no row | allow |
| running-cancelled | no row | -> done-cancelled, none | none | interrupt | refuse |
| done | no row | no row | -> done-cancelled, none | stop | allow |
| done-cancelled | no row | no row | none | stop | refuse |
