# 0005: The server never interprets a body, and never merges

Date: 2026-11-22
Status: accepted (owner, 2026-11-22, in the planning discussion)
Plan: [the outline](../outline.md) §2

## Context

- The first client stores org text. Another may store markdown.
- A client keeps its own files and its own version tracking, and syncs.
- The server cannot merge text whose format it does not know.

## Decision

1. **A body is opaque text.** Each node carries a `content_type`, such as `text/org`.
2. **A conflicting write is refused** (ADR-0004). The client merges and writes again.
3. **Search indexes the raw text** of title and body.
4. **The client can fetch any old revision,** so it can find a common ancestor for a
   three-way merge.

## Consequences

- Search sees markup as words. Accepted for v1.
- A link written inside a body is invisible to the server. Only typed links (ADR-0003)
  are known to it.

## Amendment, 2026-11-28: what search indexes

Status: accepted (owner, 2026-11-27 and 2026-11-28, as slice 7b's Q1, Q3 and R1)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **Search indexes a node's tags and a Contact's words too,** beside the
   raw title and body. This widens point 3.
2. **The tokenizer is SQLite's `unicode61`.** What is a word is its to say.
3. **The server reads a body for one more thing: an excerpt,** the raw
   text's opening 240 characters (E1). It still interprets none.

**Consequences**

- `c++` is searched as `c`. Punctuation alone finds nothing.
- A SQLite upgrade that changes the tokenizer's tables wants
  `techo search rebuild` (H6). 3.45.1 and 3.53.1 agree.
