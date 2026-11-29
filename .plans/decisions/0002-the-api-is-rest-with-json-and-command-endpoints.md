

## Amendment, 2026-11-28: the excerpt, and a cap on words

Status: accepted (owner, 2026-11-28, as slice 7b's E1 and E2, after the build's review)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **An excerpt is the newest body's opening 240 characters,** always a
   string. This replaces point 6 of the amendment above. FTS5's `snippet`
   cost 5 s for one note of 65 KiB of one word, and nothing can interrupt a
   read yet.
2. **A query holds at most 16 words in all,** beside its 10 terms: a phrase
   is one term however long.

**Consequences**

- An excerpt does not show where the match is. One that does can come back
  in the same member once slice 7c can interrupt a read.
