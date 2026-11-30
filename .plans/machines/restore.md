# The restore machine

Generated from the table in `src/techo/restore-steps.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

`techo restore FILE`, with every other program that uses the database
stopped. Each state waits for one command's answer; the library's header
is the shell's contract. The run first locks the database's directory,
which every other techo command that opens the database holds shared
while it runs; where the directory cannot be locked, the run goes on and
says so. Before the copy, nothing changes but the dead parts of earlier
runs, removed only while the lock is held, and what the probe's lock does
as SQLite's own recovery: a `-wal` beside the live file is folded into
it, whoever's it is, and a hot journal rolled back. Until the copy is in
place, every failure after the copy began removes it (`cleaning`),
letting go of the hold first (`releasing`); a failed sync leaves the
placed copy and ends 1. From the hold until the release, every
connection that takes a lock on the old file, or has one, is refused;
the scan (`scanning`) refuses the run when another program has the file
open without a lock. Not seen, and so not kept out: a program that opens
the file after the scan and before the move aside, and a process the
scan cannot look into (another user's, when not root; one on the host
or in another container). Such a program writes the old file's frames
by name beside the restored copy. Over a file that is no database the
hold holds nothing; the scan runs all the same. The release comes while
nothing is at the live name, and the copy is placed after it. A part an
earlier run left is never placed: no path reaches `placing` but through
`copying`, and the part's name is the run's own.

```mermaid
stateDiagram-v2
    locking --> looking: held, unlocked
    locking --> ended: busy
    looking --> inspecting-backup: seen
    looking --> ended: failed, file-missing, same-file, live-dangling, live-foreign, sides-left
    inspecting-backup --> probing: over-live
    inspecting-backup --> removing-parts: no-live
    inspecting-backup --> ended: unreadable, foreign, newer, damaged
    probing --> removing-parts: free
    probing --> ended: busy, read-only, cannot-open, gone, sides-left
    removing-parts --> copying: done
    removing-parts --> ended: failed
    copying --> marking: done
    copying --> cleaning: failed
    marking --> converting: written, no-table
    marking --> cleaning: failed
    converting --> checking-copy: done
    converting --> cleaning: failed
    checking-copy --> owning: whole
    checking-copy --> placing: whole-no-live
    checking-copy --> cleaning: unsound
    owning --> holding: done, not-owner
    owning --> cleaning: failed
    holding --> scanning: held
    holding --> releasing: changed
    holding --> cleaning: busy, read-only, cannot-open, gone
    scanning --> moving-sides: clear, unseen
    scanning --> releasing: open
    moving-sides --> moving-aside: done
    moving-sides --> releasing: failed
    moving-aside --> releasing: done, failed
    releasing --> placing: clear
    releasing --> cleaning: left, failed, let-go
    placing --> syncing: done
    placing --> cleaning: taken, failed
    syncing --> ended: done, failed
    cleaning --> ended: done, failed
```

## The rows

Any other pair cannot happen: the step raises.

| State | Event | Next | Command |
|---|---|---|---|
| locking | held | looking | look |
| locking | unlocked | looking | look |
| locking | busy | ended | end |
| looking | seen | inspecting-backup | inspect-backup |
| looking | failed | ended | end |
| looking | file-missing | ended | end |
| looking | same-file | ended | end |
| looking | live-dangling | ended | end |
| looking | live-foreign | ended | end |
| looking | sides-left | ended | end |
| inspecting-backup | over-live | probing | probe |
| inspecting-backup | no-live | removing-parts | remove |
| inspecting-backup | unreadable | ended | end |
| inspecting-backup | foreign | ended | end |
| inspecting-backup | newer | ended | end |
| inspecting-backup | damaged | ended | end |
| probing | free | removing-parts | remove |
| probing | busy | ended | end |
| probing | read-only | ended | end |
| probing | cannot-open | ended | end |
| probing | gone | ended | end |
| probing | sides-left | ended | end |
| removing-parts | done | copying | copy |
| removing-parts | failed | ended | end |
| copying | done | marking | mark |
| copying | failed | cleaning | remove |
| marking | written | converting | set-wal |
| marking | no-table | converting | set-wal |
| marking | failed | cleaning | remove |
| converting | done | checking-copy | inspect-part |
| converting | failed | cleaning | remove |
| checking-copy | whole | owning | own |
| checking-copy | whole-no-live | placing | rename |
| checking-copy | unsound | cleaning | remove |
| owning | done | holding | hold |
| owning | not-owner | holding | hold |
| owning | failed | cleaning | remove |
| holding | held | scanning | scan |
| holding | changed | releasing | release |
| holding | busy | cleaning | remove |
| holding | read-only | cleaning | remove |
| holding | cannot-open | cleaning | remove |
| holding | gone | cleaning | remove |
| scanning | clear | moving-sides | move-sides |
| scanning | open | releasing | release |
| scanning | unseen | moving-sides | move-sides |
| moving-sides | done | moving-aside | rename |
| moving-sides | failed | releasing | release |
| moving-aside | done | releasing | release |
| moving-aside | failed | releasing | release |
| releasing | clear | placing | rename |
| releasing | left | cleaning | remove |
| releasing | failed | cleaning | remove |
| releasing | let-go | cleaning | remove |
| placing | done | syncing | sync-directory |
| placing | taken | cleaning | remove |
| placing | failed | cleaning | remove |
| syncing | done | ended | end |
| syncing | failed | ended | end |
| cleaning | done | ended | end |
| cleaning | failed | ended | end |
