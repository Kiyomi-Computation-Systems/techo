

## Amendment, 2026-11-28: what bounds a search until slice 7c

Status: accepted (owner, 2026-11-28, as slice 7b's E1 and E2)
Plan: [slice 7b](../2026-11-27-slice-7b-search.md)

1. **"A search is bounded by its caps alone" was false as built:** the
   excerpt's `snippet` was not bounded by any cap. It is gone (ADR-0002,
   amended), and a query's words are capped at 16.
2. **Still unbounded but by the account's own data:** one broad prefix, and
   a common word behind a filter few nodes pass.
