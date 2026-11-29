# Slice 7b: search

Date: 2026-11-27
Status: built and reviewed; E1 and E2 (the build review's) decided 2026-11-28 and replace R1's and H3's excerpt. Earlier: the owner decided Q1 to Q7 on 2026-11-27 (below). Planned 2026-11-28
(from "The second probe" on); the owner decided R1 to R8 on 2026-11-28, each
as recommended. Reviewed 2026-11-28 (the last section): where it and the
text above disagree, the review wins. The owner decided H1 to H6 on 2026-11-28 and left R2 as it was. Not built. It follows [7a](2026-11-27-slice-7a-tags.md), merged as #23.
Records: ADR-0004 (the index points at `nodes.num`), ADR-0005 (search indexes
the raw text), ADR-0008 and the
[loop-stall report](research/2026-11-22-loop-stall.md), ADR-0012.

## Decisions (the owner's, 2026-11-27)

| # | Decided |
|---|---|
| Q1 | Search covers the title, the body, the tags and a Contact's props. |
| Q2 | Techo's own small query syntax: every word required, `"a phrase"`, `prefix*`. SQLite's own syntax is never passed through. |
| Q3 | SQLite's default tokenizer (`unicode61`), named in one place. A command `techo search rebuild`, with no options, run with the server stopped. No setting. The choice may be revisited by a migration. |
| Q4 | Results come newest made first: the index's own order, paged by cursor. Ranking by relevance may be added later as an option. |
| Q5 | Filters: state (active unless asked; trashed only when asked), kind, tag, parent. |
| Q6 | Each result has an excerpt. Cap how much of a body an excerpt reads. |
| Q7 | The index forgets a purged node's words. Held by a test. |

**Why no tokenizer setting (Q3):** the tokenizer is part of the index's table,
so a setting needs a rebuild and a check at start; search would differ from
one server to the next; and the query translator, the guide and every suite
would be doubled. The rebuild command is needed anyway, to repair an index,
and makes a later change one migration.

## What the probe found (2026-11-27)

`build/probe-7/search.sps`: 200,000 notes, half English of 300 words and half
Japanese of about 190 with no spaces, the body in the snapshot as the schema
has it, an external-content FTS5 table over a view, kept by one trigger on
`revisions`. Synthetic text, and the file in the operating system's cache.
A page of 51; each pair is `unicode61` / trigram.

| Measure | `unicode61` | trigram |
|---|---|---|
| Index, for 391 MiB of snapshots | 316 MiB | 878 MiB |
| Fill, 200,000 notes | 50 s | 135 s |
| A replace of a 2 KB body | median under 1 ms, worst 31 | median 1, worst 48 |
| A replace with a 1 MiB body | 74 to 122 ms | 84 to 252 ms |
| A word in every English note, by relevance | 85 ms | 257 ms |
| The same, newest changed first | 19 ms | 102 ms |
| The same, newest made first | under 1 ms | under 1 ms |
| A prefix of 3 letters, newest made first | 17 ms | 3 ms |
| 51 excerpts from 2 KB bodies | 1 ms | 2 ms |
| 51 excerpts from 100 KiB bodies | 11 ms | 33 ms |
| A rare Japanese word of 3 characters | 4 found of 131 | 131 |
| A Japanese word of 2 characters | almost none | none |
| A scan by `LIKE` for 2 characters | 27 ms at 20,000 notes; over 110 at 200,000 | the same |

- **Neither tokenizer searches Japanese well.** `unicode61` finds a word only
  where it stands alone between spaces or punctuation. Trigram finds nothing
  under three characters. A tokenizer of character pairs would need C code in
  chez-sqlite3: kept ready, with a brief to that repository when wanted.
- **Trigram with `detail=none`** refuses any phrase: unusable.
- **The index stayed whole** through every replace (`integrity-check`).
- **Not measured:** a replace of 1 MiB with no index, for a baseline; 51
  excerpts from bodies of 1 MiB (by the row above, 110 to 340 ms); a cold
  disk; the tags and props columns of Q1.
- **To confirm in the plan's probe:** that `日本*` finds a run of text that
  begins with 日本, before the guide says so.

## The second probe (2026-11-28)

`build/probe-7b/design.sps`, `jt.sps` and `q.sps`: the tables as migration 7
leaves them, 200,000 nodes of one account (notes of 300 English words, 1 in
100 a Contact) and 1,000 of another, one index over owner, title, body, tags
and a Contact's words. Run on SQLite 3.53.1 and on CI's 3.45.1. The file is
in the operating system's cache. A page is 51.

| Measure | Found |
|---|---|
| Index, for 389 MiB of snapshots | 265 MiB |
| Fill | 63 s; a rebuild of the whole index 17 to 22 s |
| A common word, newest made first | under 1 ms, for either account |
| The same from a cursor in the middle | 1 ms |
| The same, with a filter only 10 nodes pass (state, kind or parent) | 48 to 53 ms: it walks all 199,000 matches |
| The same, a tag on 10 nodes | 107 to 111 ms |
| Ten common words | 4 ms |
| A prefix of 3 letters | 38 to 76 ms |
| A prefix of 2 letters | 908 ms at 50,000 notes, so seconds at 200,000 |
| The same two with a prefix index (`prefix='2 3'`) | 4 ms and 1 ms; the index is 538 MiB, the fill 93 s |
| 51 excerpts, bodies of 2 KB, 100 KiB, 1 MiB | 1, 12 and 115 ms |
| 51 excerpts, none read from a body over 64 KiB | under 1 ms |
| A replace of a 2 KB body | median under 1 ms, worst 35 |
| A rename step of 500 nodes of 2 KB, the index kept | 74 to 115 ms with its commit (18 to 48 before the index) |
| A rename step over 51 bodies of 100 KiB, of 1 MiB | 103 ms; 2.1 s |
| The sum of a tag's bodies' sizes, by `octet_length` | 1 ms (15 by `length`) |

- **A table function in the index's view breaks the index's own tools.**
  With `json_tree` in the view, a search and an excerpt work, but
  `rebuild` fails ("no such table: main.json_tree") and `integrity-check`
  fails, on both versions. So a Contact's words cannot be worked out by the
  view. A plain subquery with `group_concat`, for the tags, is sound.
- **FTS5's `secure-delete` is unusable.** It makes a rename step 30 times
  slower (2.5 s for 500 small nodes, 25 s for 51 of 1 MiB), and on 3.45.1
  the index then fails its integrity check.
- **Without it, a purged node's words leave the search at once, and leave
  the file later.** Search finds nothing and the vocabulary has no such
  word, but the word's bytes stay in two of the index's pages until those
  pages are merged or the index is rebuilt.
- **Putting the owner in the match works.** The other account's 199,000
  matches cost nothing. Without it a search would walk another account's
  matches to find its own.
- **`日本*` finds a run that begins with 日本,** and `日本` alone finds it only
  between spaces or punctuation, as the first probe said. `c++` is searched
  as `c`. A term with no letter or digit (`++`) is ignored beside other
  terms and finds nothing alone. A quote inside a term, doubled, is safe;
  `NEAR`, `AND`, `OR`, `NOT` in quotes are words.
- **An excerpt of the body, when the match is in the title only, is the
  body's opening words.** Letting SQLite pick the column can pick the
  owner's.
- **Not measured:** a cold disk; two searches at once on the two readers.

## Decided by the owner, 2026-11-28

Each as recommended: the third column is the decision.

| # | Question | Decided |
|---|---|---|
| R1 | The route and the answer | `GET /v1/search?q=`, with the list's `state`, `kind`, `tag`, `parent`, `limit` and `after`. Each item is the list's item plus `"excerpt"`: a string, about 24 words of the body around the first match, or the body's opening words; `null` for a body over 64 KiB. No marks on the matched words yet: a member can be added later. |
| R2 | Tags are in the index (Q1), so a rename or removal of a tag must index each node again, and reads its body to do it. A step of 500 small nodes holds the writer 74 to 115 ms, not 18 to 48; with large bodies, seconds | Keep tags in the index. A step stops at 500 nodes **or 1 MiB of bodies**, whichever comes first, and always takes one node. The answer's `left` already says to call again. The other choice: tags out of the index, found only by `?tag=`; the step stays as it is. |
| R3 | What "forgets" means (Q7) | A purged node's words are gone from search in the same transaction, held by a test. Their bytes may stay in the index's file until `techo search rebuild`, which a second test holds. The guide says so. |
| R4 | ADR-0013 left "interrupt a read at its deadline" to slice 7. A search is the first read a client can make slow by what it types | Its own slice, 7c, straight after this one: it changes the doorway's threads and wants its own review. Until then the caps below bound a search. |
| R5 | Whether search shows what is inside a trashed folder | Yes: by each node's own state, as every list does (T6). |
| R6 | A prefix: how short, and whether to index prefixes | At least 2 characters, no prefix index. A broad 2-letter prefix can take seconds at 200,000 notes until 7c. The other choices: a prefix index (fast, the index doubles, a write costs twice) or a floor of 3 (which refuses `日本*`). |
| R7 | A Contact's searchable words | Every string in its props, in order, joined by spaces, kept in a new column `nodes.words`. Member names (`emails`, `address`) are not words. |
| R8 | What a query may be | `q` of 1 to 256 characters and at most 10 terms; else 400. Inside those caps no text is a syntax error: an unclosed quote runs to the end, and anything else is a word. |

## The design

### The route

`GET /v1/search`, a read, with a key.

| Parameter | Meaning |
|---|---|
| `q` | The query, required (R8) |
| `state` | As the list's: `active` unless asked |
| `kind` | One kind, optional |
| `tag` | Repeated, at most 10, each folded as the list folds it |
| `parent` | As the list's |
| `limit`, `after` | As the list's: `after` is a node's id, the last item's |

The answer is `{"items":[...],"next":id-or-null}`, newest made first. A
refusal is the one error format, `invalid_request`, 400.

### The query, pure, in a new `(techo search)`

- `parse-query : String -> (U (Listof Term) 'invalid)`. A term is a word, a
  phrase or a prefix. Split on spaces; `"` opens a phrase that runs to the
  next `"` or the end; a word that ends in `*` is a prefix of what is before
  it. `'invalid` for no term, over 10 terms, over 256 characters, or a
  prefix with under 2 letters or digits.
- `match-text : String (Listof Term) -> String`. The text handed to SQLite:
  `owner : "<the owner's id in hex>" AND {title body tags props} : (...)`,
  each term in double quotes with any quote inside doubled, a prefix with
  `*` after its closing quote. So no character of `q` is ever SQLite's
  syntax, and no term can match the owner column.
- The tokenizer is named once, in the migration. The code holds no copy of
  its rules: what is a word is SQLite's to say.
- `contact-words : Props -> String`, in `(techo contact)`: R7.

### Migration 8, "search"

1. `ALTER TABLE nodes ADD COLUMN words TEXT NOT NULL DEFAULT ''`.
2. Fill `words` for the Contacts there are, by `json_tree` in an `UPDATE`:
   a statement may use it, a view may not. A test holds this equal to
   `contact-words` over the props corpus.
3. `CREATE VIEW nodes_text`: for each node with a snapshot, its `num`, its
   owner in hex, its title, its newest snapshot's body, its tags joined in
   order, its `words`. A purged node has no snapshot, so no row.
4. `CREATE VIRTUAL TABLE nodes_fts USING fts5(owner, title, body, tags,
   props, content='nodes_text', content_rowid='num',
   tokenize='unicode61')`.
5. `INSERT INTO nodes_fts(nodes_fts) VALUES('rebuild')`: about 20 s for
   200,000 notes.

### The store

- **Two statements keep the index,** `forget` and `learn`, each reading the
  node's row of `nodes_text`: `forget` before a change, `learn` after it, in
  the change's own transaction. No trigger: a rename step is set-based, and
  a trigger would index a Task's command, which changes no word.
- **Who calls them:** a create (learn); a replace and a restore (both); a
  purge (forget); a rename or removal step (both, over the nodes picked).
  A Task's command, a move and a change of state call neither.
- **The step's budget (R2):** the nodes picked are the first 500 carriers, cut
  where their bodies' sizes pass 1 MiB, never under one node.
- **`search-page`:** one statement. The index drives, newest first
  (`CROSS JOIN`, so the order is fixed); `nodes` by `num`; the owner again on
  `nodes`; the filters as `? IS NULL OR ...`; ten places for tags, each an
  `EXISTS` on `node_tags`; the cursor as `rowid <` the `num` of `after`. The
  excerpt is `snippet` of the body column, inside a `CASE` on the body's
  `octet_length`. A plan test holds it on both SQLite versions.
- **`octet_length` needs SQLite 3.43.** CI's 3.45.1 has it; the constraints
  will say so.

### The command

`techo search rebuild`: with the server stopped, as `migrate` is run. One
transaction, on a connection opened by `open-techo-db`, so freed pages are
overwritten. It takes no option (Q3).

## What must hold, and what would catch a break

| # | Rule | Caught by |
|---|---|---|
| S1 | The index is exactly the view: no node missing, none stale | FTS5's own `integrity-check`, run by the model after every request, and by the store's tests after each write procedure |
| S2 | A search answers only the asker's nodes | The model, with two accounts sharing every word; a mutant that drops the owner from the match |
| S3 | No text of `q` reaches SQLite as syntax, and none raises | `match-text` over generated strings, each run against a real index: no raise, no 500 |
| S4 | A purged node is not found, by any of its words | The model; and a store test that reads the vocabulary |
| S5 | After `search rebuild` the file holds no byte of a purged node's word | A test that reads the file |
| S6 | The answer is newest made first, and paging by `after` neither skips nor repeats | The model, paging every search to its end |
| S7 | A filter means what the list's means | The model: a search for a word in every node equals the list under the same filters |
| S8 | A rename step keeps the index, and stops at its budget | The store's tests, with bodies that pass 1 MiB; the model's crowd seeds |
| S9 | A refused request makes no job | The route's tests, as for tags |
| S10 | A database from before migration 8 finds its old nodes, Contacts by their words too | The migration's tests on a file made by the shipped migrations |

## How it is checked

- The suites, on SQLite 3.53 and on 3.45.1 before the first push
  (`build/ci-sqlite/`).
- The model gains search: its words come from a corpus of plain ASCII words,
  so it needs no tokenizer of its own to say what should be found.
- A draft PR after the first task, so CI runs from the start.
- A read-only adversarial review of this plan, then of the build.

## The work

1. **Pure:** `(techo search)` and `contact-words`, with their tests.
2. **Migration 8 and the store:** the column, the view, the index, `forget`
   and `learn` in each write procedure, the step's budget, `search-page`,
   the plan test, the tests on an old file.
3. **The route and the command:** `GET /v1/search`, `techo search rebuild`,
   the guide, the changelog.
4. **The model:** search in the model and its corpus, S1 after every request.
5. **Records:** ADR-0005 and ADR-0013 amended as decided, the schema, the
   constraints, the lifecycle table if the step's budget changes its text.

Tasks 2 and 3 share `node-store.sls` and `node-routes.sls` with nothing
else; one agent at a time on each.

## Not in this slice

- Ranking by relevance (Q4), marks on matched words (R1), a tokenizer for
  Japanese (Q3).
- Interrupting a slow read (R4): slice 7c.
- The change feed: slice 8, from issue #21.

## The review of this plan (Opus, 2026-11-28)

Read-only. Its probes are in `build/review-7b/` (20 programs), on files made
by the shipped migrations and a draft of migration 8, through
`open-techo-db`, on SQLite 3.53.1 and 3.45.1. I reproduced B1, B2, B3 and
B10 myself (`build/verify-7b/v.sps`) and read the code for B4, B6 and B8.

### Blockers, and what they change

| # | Found | Change |
|---|---|---|
| B1 | A NUL in `q` is a 500: FTS5 reads the match as a C string and raises "unterminated string". Of 20,000 fuzzed queries, every raise held U+0000 and no other did | `parse-query` refuses any U+0000 |
| B2 | The plain `integrity-check` passed seven corruptions made on purpose. With `rank` set to 1 it caught all seven. It is an INSERT, so a read-only connection refuses it | S1 uses `INSERT INTO nodes_fts(nodes_fts, rank) VALUES('integrity-check', 1)`, in a write job or on a test's own connection |
| B3 | A row written straight into the tables, never learned, corrupts the index at its first forget, and stays corrupt. The model's seeds and the store's tests write rows straight in | Whatever writes nodes straight in rebuilds the index before the first request |
| B4 | A purge empties the title and props, and knows nothing of `words`: a purged Contact's names would stay in its row | `purge-node` sets `words = ''`; a law says so |
| B5 | Nothing said who computes `words`. A restore reads its props inside the job, where a Scheme parse could raise with props | The store computes `words` in SQL, in the statement that writes props, by the migration's own expression. `contact-words` is a test's oracle only |
| B6 | "A Task's command calls neither" cannot be: `write-node!` serves the replace, the restore and the Task commands | Forget and learn always run in `write-node!`. A Task command on a 700 KB body costs about 50 ms more |
| B7 | A step that learns by the new tag learns nodes it never forgot (corruption), and the probe's `picked` table was a schema change in a job | Forget the carriers by the old tag before any change; learn by the step's own change rows, `seq` above the one read first |
| B8 | `? IS NULL OR` fails the store's `owner-scoped?` test, which refuses any `OR` | Filters as `n.kind = coalesce(?, n.kind)` and `CASE`. Tags bound rarest first (ten tags with a rare one: 148 to 33 ms); no search when a tag is on no node |
| B9 | Counting a prefix's letters by Chez lets `a` + U+0903 + `*` through as `a*`: 1.4 s at 50,000 notes | Count only the last run of characters of general category L or N. Twenty-one code points still slip through: recorded |
| B10 | Ten copies of one 2-letter prefix: 6.6 to 6.9 s at 50,000 notes, a reader held throughout | `parse-query` drops repeated terms |
| B11 | The cursor: a node purged between pages must still page on, and an id that is no node of the account must not error | `f.rowid < CASE WHEN ? IS NULL THEN 9223372036854775807 ELSE (SELECT a.num FROM nodes a WHERE a.owner = ? AND a.id = ?) END`: a purged row's `num` is read; an unknown id is an empty page |
| B12 | The view's `group_concat(... ORDER BY ...)` needs SQLite 3.44, not 3.43 | The floor is 3.44 |

### The interface, pinned

**Migration 8,** five statements:

1. `ALTER TABLE nodes ADD COLUMN words TEXT NOT NULL DEFAULT ''`
2. `UPDATE nodes SET words = coalesce((SELECT group_concat(value, ' ') FROM json_tree(nodes.props) WHERE type = 'text' AND coalesce(key, '') NOT IN ('kind', 'grammaticalGender', 'organizationId', 'countryCode')), '') WHERE kind = 'contact' AND state <> 'purged'` (H1; tried on a card with each member, 2026-11-28)
3. `CREATE VIEW nodes_text AS SELECT n.num AS num, lower(hex(n.owner)) AS owner, n.title AS title, r.body AS body, coalesce((SELECT group_concat(t.tag, ' ' ORDER BY t.tag) FROM node_tags t WHERE t.owner = n.owner AND t.node = n.id), '') AS tags, n.words AS props FROM nodes n JOIN revisions r ON r.node = n.id AND r.revision = (SELECT max(revision) FROM revisions WHERE node = n.id)`
4. `CREATE VIRTUAL TABLE nodes_fts USING fts5(owner, title, body, tags, props, content='nodes_text', content_rowid='num', tokenize='unicode61')`
5. `INSERT INTO nodes_fts(nodes_fts) VALUES('rebuild')`

`check-migrations` takes it and `migrate!` applies it on both versions. The
file's objects go from 19 to 25.

**`(techo search)`, pure:**

- `query-cap` 256, `query-term-cap` 10, `query-prefix-cap` 1, `prefix-floor`
  2, `excerpt-read-cap` 65536, `excerpt-tokens` 24, `excerpt-cap` 240.
- `Term = (Pair (U 'word 'phrase 'prefix) String)`.
- `parse-query : Any -> (U (Listof Term) 'invalid)`, never raising.
  `'invalid` for: no string; 0 or over 256 characters, counted before any is
  read; any U+0000; no term; over 10 terms once repeats are dropped; over
  one prefix term (H2); a prefix whose last run of letters or digits is
  under 2. Outside a phrase terms
  split on `char-whitespace?`. A `"` ends the word and opens a phrase to the
  next `"` or the end. A word ending in `*` is a prefix of the word without
  it. A `*` right after a closing quote makes the phrase's last word a
  prefix. An empty phrase or word is no term.
- `match-text : String (Listof Term) -> String`: the owner's hex and the
  terms to `owner : "<hex>" AND {title body tags props} : ("t1" "t2"* ...)`,
  each `"` inside a term doubled. It runs in the job, where the owner is
  known.

**`(techo tags)`:** `tag-step-bytes` 1048576.

**`(techo node-store)`:**

- Statements `forget-node`, `learn-node` (each `... FROM nodes n CROSS JOIN
  nodes_text v WHERE n.owner = ? AND n.id = ? AND v.num = n.num`),
  `retag-pick` rewritten for the budget, `retag-seq`, `forget-carriers`,
  `learn-changed`, `search-page`, `rebuild-index`, `index-check`. The last
  two join the statements exempt from the owner rule: no client reaches them.
- Order in `write-node!`: forget, the update, tags, snapshot, learn, change.
  In `purge-node!`: forget first. In `insert-node!`: learn after the
  snapshot.
- `search-page : Tx Bytevector String String (U String #f) (U 'any #f Bytevector) (Listof String) (U Bytevector #f) Natural -> (Listof (Pair Node (U String #f)))`
- `rename-tag! : Tx Bytevector String String Natural Natural Natural -> (Pair Natural Natural)` (owner, from, to, cap, budget, now); `remove-tag!` likewise.
- `rebuild-index! : Tx -> Natural` (the view's rows); `index-intact? : Tx -> Boolean` (`#t`, or it raises).
- The budget: carriers by id in any live state, each with its newest body's
  `octet_length`. The first always; each later one while the running sum is
  at most the budget; no more than the cap.

**`GET /v1/search`:** the answer is `{"items":[<the list's node> +
"excerpt": String or null], "next": id or null}`. Before any job, 400
`invalid_request` for `q` missing, repeated or refused; a `kind` that is no
kind, or repeated; `state`, `parent`, `limit`, `after`, `tag` as the list
refuses them. In the job: 401, then 404 for a `parent` that is no node of
the account. The excerpt is `substr(snippet(nodes_fts, 2, '', '', '…', 24), 1, 240)`
(H3) when the newest body is at most 65,536 bytes, else `null`.

**`techo search rebuild`:** a new `(techo search-rebuild)`, built as
`users.sls` is: `check-db`, the doorway set up read-write, one write job.
Exit 0 with "the search index is rebuilt: N nodes"; 1 with `check-db`'s
line, or the busy or moved line; 2 for a wrong word after `search`.

### Answers the plan lacked (measured)

| Case | Answer |
|---|---|
| `q` of only punctuation or an emoji | 200, no items. Beside other terms it is ignored |
| `work-space`; `space`; `c++` | The phrase "work space", so the tag is found; every node tagged `work-space`; `c` |
| `ｗｏｒｋ` (full width) | Not folded: it misses the tag `work`. `cafe` and `café` find each other |
| A match only in the title, tags or words | The body's first 24 tokens |
| Which part of the body an excerpt shows | The window with the most of the query's terms, not the first match |
| An empty body; 65,536 and 65,537 bytes; one token of 60,000 bytes | `""`; an excerpt and `null`; an excerpt of 60,005 characters |
| `VACUUM` and `VACUUM INTO` | Keep `num`, and the index stays whole |
| A rebuild beside a running server | Safe: readers see the old index until it commits; other writes wait, then 503 |
| `optimize` or `rebuild` after a purge, and a checkpoint | No byte of the word in the file. The `-wal` holds it until the checkpoint |
| A SQLite whose tokenizer tables differ | A forget would give other tokens, and corrupt. 3.45.1 and 3.53.1 agree |

### What the plan said that was wrong

- **The step's cost.** Both probes ran with `synchronous = NORMAL` and no
  `secure_delete`. On the server's settings a step of 500 small nodes is 155
  to 158 ms with the index, 43 to 68 without. Under the budget: 93 to 96 ms
  for one body of 690 KiB, 139 to 141 for two of 413 KB.
- **"The caps bound a search" (R4).** Ten distinct 2-letter prefixes: 1.0 s
  at 50,000 notes. Ten common tags none shares: 145 to 158 ms.
- **"The code holds no copy of the tokenizer's rules":** the prefix floor
  counts letters (B9).
- **"About 24 words around the first match":** see the table above.
- **"As `migrate` is run, with the server stopped":** `migrate` enforces
  nothing.
- **"The model needs no tokenizer":** only if its search words share no
  token with its titles, bodies, tags and props, and its bodies are 24
  tokens or fewer.
- **S2:** the model cannot see the owner dropped from the match, since the
  join still filters. It needs a store test that binds another account's
  hex.
- **`docs/running.md`, "a deleted node's text is overwritten at once":**
  false of the index's pages.

### Measured by the review

50,000 notes of one account, 1,000 of another; ms; 3.53.1 / 3.45.1.

| What | 3.53.1 | 3.45.1 |
|---|---|---|
| Migration 8's rebuild; its `-wal` before the commit | 3,546; 75 MiB | 3,450; 75 MiB |
| The file, before and after | 159 to 231 MiB | the same |
| The integrity check, `rank` 1, the whole file | 1,034 | 991 |
| The same at 150, 600 and 1,100 small nodes | 1, 2, 4 | the same |
| A search, no filter; filtered to 10 nodes | 2; 15 to 16 | 2; 14 to 16 |
| A rare tag; a tag no node has | 32; 31 | 34; 29 |
| `ba*`; ten copies; ten distinct 2-letter prefixes | 700; 6,887; 1,052 | 681; 6,718; 1,036 |
| A replace of 2 KB, with and without the index (median, worst) | 2 (34); 1 (6) | 2 (31); 1 (4) |
| A replace of 690 KiB, with and without | 77; 24 | 76; 25 |
| A step of 500 small nodes, with and without | 155 to 158; 43 to 68 | 156 to 157; 43 |
| A purge of 690 KiB, with its forget | 39 | 38 |
| `optimize`; a rebuild | 577; 3,596 | 566; 3,377 |

The integrity check after every model request adds about 40 s to a run of
50 s. After each request that wrote is enough.

### Holes in the decisions, for the owner

| # | Hole | Options; the review's choice first |
|---|---|---|
| H1 | R7's "every string" takes in JSContact's own words and ids: `given`, `surname`, `title`, `org`, `contact`, `GB`, `o1` each find Contacts | Leave out the members `kind`, `grammaticalGender`, `organizationId` and `countryCode`; or every string, as decided |
| H2 | Ten distinct broad prefixes cost ten single ones | One prefix term a query until 7c; or as decided; or a prefix counts as 5 of the 10 terms |
| H3 | An excerpt has no length cap but the 64 KiB read cap: a page of 100 could carry 6.4 MiB | Also cut it to 240 characters; or as decided |
| H4 | `q` is raw, tags are stored NFKC: full-width `ｗｏｒｋ` misses the tag `work` | Raw, and the guide says so; or fold `q`, which then misses full-width text in a body |
| H5 | The rebuild beside a running server is safe; writes answer 503 while it runs | Allow it, as the `user` commands are, the guide saying the purge promise holds only with the server stopped; or "stop the server", unenforced |
| H6 | A SQLite upgrade that changes the tokenizer's tables corrupts the index at the next forget | The guide says to rebuild after such an upgrade; or record the version beside the index and refuse to serve on a change |

**Decided by the owner, 2026-11-28:** each the review's choice.

| # | Decision |
|---|---|
| H1 | A Contact's words leave out the members `kind`, `grammaticalGender`, `organizationId` and `countryCode`. |
| H2 | One prefix term a query, else 400, until slice 7c. Ten distinct 2-letter prefixes measured 1.0 s against 0.7 s for one, but terms that do not narrow each other cost as ten copies do (6.9 s). Lifting the limit later breaks no client. |
| H3 | An excerpt is also cut to 240 characters. |
| H4 | `q` stays raw. The guide says a full-width query misses a tag. |
| H5 | The rebuild may run beside a server. The guide says the purge promise (R3) holds only with the server stopped. |
| H6 | The guide says to rebuild after a SQLite upgrade that changes the tokenizer's tables. |

R2 stands on the corrected cost: a step of 500 small nodes holds the writer
about 155 ms. The cap is not in the API (`left` says to call again), so it
can drop later.

### The tests, as reviewed

- **S1:** add: a word only in an older snapshot is not found; a Contact is
  found by its new words after a restore.
- **S2:** an exact-text test of `match-text`; a store test binding B's hex
  with A as the owner answers nothing.
- **S3:** the generator's alphabet holds U+0000, `"`, `*`, `():{}^+-`,
  `NEAR`, `AND`, `OR`, `NOT`, a tab, U+3000, combining marks, U+FFFD and
  astral characters.
- **S4:** the vocabulary is read on a plain connection, never in a job.
- **S5:** search the file for the word without its first character (terms
  are stored prefix-compressed); assert it is there before the rebuild;
  close every connection first; a Contact's word too.
- **S6:** a model event that pages, purges the last item's node, pages on.
- **S7:** compare sets, not order; two or more tags with partial overlap.
- **S8:** boundary tests in the store at exactly 1,048,576 bytes, `<`
  against `<=`, the newest body against an older one; one model seed with
  large bodies.
- **S9:** a NUL in `q`, a repeated `q`, a bad `kind`.
- **S10:** old trashed and archived nodes; an old purged Contact with
  `words` of `''`.
- **Added:** a plan test of `search-page` on both versions, no temp b-tree;
  it holds no ` OR `; `body` appears only in the excerpt's `CASE`; the
  excerpt at 65,536 and 65,537 bytes with multi-byte characters; the
  command's exits 0, 1 and 2.

### The work, as reviewed

0. **Records** (mine): the ADR amendments and the constraints.
1. **Pure:** `search.sls`, `test-search.sps`; the constant in `tags.sls` and
   its suite; the oracle in `contact.sls` and its suite.
2. **Migration 8 and the store:** `migrations.sls`,
   `shipped-migrations.scm`, `test-migrations.sps`; the object counts in
   `test-db.sps` and `test-integration.sps`; `node-store.sls` and its suite,
   its straight-in rows rebuilt; the arity of the rename and remove calls in
   `node-routes.sls` and its suite. Tasks 1 and 2 can run together.
3. **The route and the command:** `node-routes.sls` and its suite,
   `cli.sls`, `test-cli.sps`, `search-rebuild.sls` and its suite,
   `techo.sps`, `docs/api.md`, `docs/running.md`, `CHANGELOG.md`,
   `test-integration.sps`.
4. **The model:** `nodes-model.sls`, `test-nodes-model.sps`: a rebuild after
   the straight-in seeds, S1 after each request that wrote.
5. **The adversarial review** of the build.

### The build (2026-11-28)

- **Task 1** (Sonnet): `(techo search)` and `contact-words`. Readings taken:
  `"a b"*` is refused (its prefix is `b`); a query over the cap is refused
  for its length before a NUL is looked for; a phrase of only spaces is a
  term.
- **Task 2** (Opus): migration 8 and the store. Beyond the pinned interface:
  a third exempt statement, `index-rows` (`changes()` after FTS5's rebuild
  is 1, so `rebuild-index!` counts the view); a refused `write-node!` learns
  its row back before it raises; `search-page` takes owner, match, state,
  kind, parent, tags, after, n; `retag-pick` sorts at most the cap's rows.

- **Task 3** (Opus): the route, the command, the guide. Readings taken: an
  `after` that is no node of the account is an empty page (the list pages
  past one, since it orders by id; search orders by `num`); `kind` is exact
  lower case; the command says "1 node" for one; `excerpt` is an item's last
  member. The list's parsing moved into `node-filters` and `parent-found!`,
  shared with search. `(techo search-rebuild)` imports the store, for
  `rebuild-index!` alone: `test-app.sps` now names both importers. The
  request log holds no query string, so no `q`.

- **Task 4** (Opus): the model. The index is rebuilt after the seeds, by
  the statement itself. S1 runs after each request that made a write job:
  about 5 s a run, not the 40 s the review feared. Search is modelled over
  a fixed vocabulary of eight words, no two alike in their first two
  letters, so the model holds no tokenizer; a corpus check holds that. The
  seeds write nodes in the order the world made them, so `num` is the
  model's newest-made-first. Heavy crowds (seeds ending in 54) pass the
  1 MiB budget. The suite takes 85 s, up from 57. Not in the model: S2, S3,
  S5, S9 and S10, which the store's and the routes' suites hold.

### The review of the build (Opus, 2026-11-28)

Read-only, 325k tokens, 26 minutes. Its probes are in
`build/review-7b-build/`.

- **Blocker, reproduced by the foreman on both versions:** the excerpt.
  `snippet` costs the square of a row's matches (traps.md): 5 s for one
  65 KiB note of one word, a page of 101 such notes minutes, inside every
  cap. R1 and H3 bounded it by bytes; ADR-0013's amendment said the caps
  bound a search. **E1, decided by the owner 2026-11-28:** the excerpt is
  the newest body's opening 240 characters, always a string, until slice
  7c can interrupt a read. No `snippet`. The 64 KiB rule and `null` go.
- **A long phrase is not capped:** 125 words over a 1 MiB body, 246 ms a
  note. The caps count terms, not words. **E2, decided by the owner
  2026-11-28:** at most 16 words in a query, counted over all its terms as
  the prefix floor counts letters and digits.
- **Fixed at once:** the 21 code points of B9 now end a prefix's run, with a
  test for each; a test that `a`, U+0301, `*` is refused (a mutant counting
  Mn as a letter had survived); the guide's "accents do not matter", its
  prefix rule and the index's size (two thirds to all of the text); the
  constraints' sentence on a caught raise.
- **Found sound, by probes:** no leak between accounts through `q`,
  `after`, `parent`, `tag` or the excerpt; the index whole after 2,400
  random jobs over every write; the purge promise on both versions;
  migration 8 over a version-7 file with every Contact of the corpus.
- **Notes kept:** a NUL in a body cuts its excerpt short; nothing checks for
  SQLite 3.44 with FTS5 at the server's start; `words` relies on
  `json_tree`'s document order; the routes' "no `q` in a 500" test cannot
  force an FTS5 syntax error, since quoting leaves none to reach.

- **E1 and E2 built** (Opus, 248k tokens, 46 minutes). The interface as it
  now is, where it differs from "The interface, pinned":
  - constants `query-cap` 256, `query-term-cap` 10, `query-word-cap` 16,
    `query-prefix-cap` 1, `prefix-floor` 2, `excerpt-cap` 240;
    `excerpt-read-cap` and `excerpt-tokens` are gone;
  - `parse-query` refuses over 16 words, summed over the terms once repeats
    are dropped; a term with no letter or digit counts none;
  - `search-page` answers `(Listof (Pair Node String))`; the excerpt is
    `substr` of the newest body, 1 to 240;
  - a body with a NUL gives the characters before it, pinned by a test;
  - no statement calls `snippet`, `highlight` or `bm25`: a test holds it,
    and a cost test holds the trap's case under 1 s (0 to 2 ms; 2.4 and
    5.1 s with `snippet` put back).
  The model compares the excerpt whole; its suite takes about 69 s.

### Records to amend

Done 2026-11-28 (task 0): the constraints, the schema, and an amendment
to each of ADR-0002, 0003, 0004, 0005, 0012 and 0013. The guide and
`docs/running.md` are task 3's. The review's list is kept in
`build/review-7b/report.md` (scratch).
