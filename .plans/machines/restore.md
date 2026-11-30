# The restore machine

Generated from the table in `src/techo/restore-steps.sls`. Do not edit.
Regenerate with `scripts/guix-env make machines`; a test fails when this file differs.

`techo restore FILE`, with the server stopped. Each state waits for one
command's answer; the library's header is the shell's contract. Before
the copy, nothing changes. After it began, every failure removes the
copy (`cleaning`). A part an earlier run left is removed, never placed:
no path reaches `placing` but through `copying`.

```mermaid
stateDiagram-v2
    looking --> inspecting-backup: seen
    looking --> ended: failed, file-missing, same-file, live-foreign, sides-left
    inspecting-backup --> probing: over-live
    inspecting-backup --> removing-part: no-live
    inspecting-backup --> ended: unreadable, foreign, newer, damaged
    probing --> removing-part: free
    probing --> ended: busy, read-only, cannot-open, gone, sides-left
    removing-part --> copying: done
    removing-part --> ended: failed
    copying --> marking: done
    copying --> cleaning: failed
    marking --> converting: written, no-table
    marking --> cleaning: failed
    converting --> checking-copy: done
    converting --> cleaning: failed
    checking-copy --> probing-again: whole
    checking-copy --> placing: whole-no-live
    checking-copy --> cleaning: unsound
    probing-again --> moving-aside: free
    probing-again --> moving-shm-aside: free-shm
    probing-again --> cleaning: busy, read-only, cannot-open, gone, sides-left
    moving-shm-aside --> moving-aside: done
    moving-shm-aside --> cleaning: failed
    moving-aside --> placing: done
    moving-aside --> cleaning: failed
    placing --> syncing: done
    placing --> cleaning: failed
    syncing --> ended: done, failed
    cleaning --> ended: done, failed
```

## The rows

Any other pair cannot happen: the step raises.

| State | Event | Next | Command |
|---|---|---|---|
| looking | seen | inspecting-backup | inspect-backup |
| looking | failed | ended | end |
| looking | file-missing | ended | end |
| looking | same-file | ended | end |
| looking | live-foreign | ended | end |
| looking | sides-left | ended | end |
| inspecting-backup | over-live | probing | probe |
| inspecting-backup | no-live | removing-part | remove |
| inspecting-backup | unreadable | ended | end |
| inspecting-backup | foreign | ended | end |
| inspecting-backup | newer | ended | end |
| inspecting-backup | damaged | ended | end |
| probing | free | removing-part | remove |
| probing | busy | ended | end |
| probing | read-only | ended | end |
| probing | cannot-open | ended | end |
| probing | gone | ended | end |
| probing | sides-left | ended | end |
| removing-part | done | copying | copy |
| removing-part | failed | ended | end |
| copying | done | marking | mark |
| copying | failed | cleaning | remove |
| marking | written | converting | set-wal |
| marking | no-table | converting | set-wal |
| marking | failed | cleaning | remove |
| converting | done | checking-copy | inspect-part |
| converting | failed | cleaning | remove |
| checking-copy | whole | probing-again | probe |
| checking-copy | whole-no-live | placing | rename |
| checking-copy | unsound | cleaning | remove |
| probing-again | free | moving-aside | rename |
| probing-again | free-shm | moving-shm-aside | rename |
| probing-again | busy | cleaning | remove |
| probing-again | read-only | cleaning | remove |
| probing-again | cannot-open | cleaning | remove |
| probing-again | gone | cleaning | remove |
| probing-again | sides-left | cleaning | remove |
| moving-shm-aside | done | moving-aside | rename |
| moving-shm-aside | failed | cleaning | remove |
| moving-aside | done | placing | rename |
| moving-aside | failed | cleaning | remove |
| placing | done | syncing | sync-directory |
| placing | failed | cleaning | remove |
| syncing | done | ended | end |
| syncing | failed | ended | end |
| cleaning | done | ended | end |
| cleaning | failed | ended | end |
