# Scope

Outstanding work, tracked in two buckets. **Completed items are deleted, not
ticked** — this file is a worklist, not a changelog. It should grow through the
early phases and dissolve as the design settles.

- **MUST FIX** — blocks progress, or is cheap now and expensive later.
- **WILL FIX** — real, but deliberately not now.

Anything settled belongs in code comments or design documentation; anything
outstanding belongs here, because nobody greps a codebase for open questions.

---

## MUST FIX

Nothing outstanding.

---

## WILL FIX

1. **`code` profile stress test** (§12 step 6): confirm the substrate needs no
   new table for deterministic, bulk-written sources.
2. **Full-text search.** An FTS5 index over `name` and `body`, if the linked
   SQLite has FTS5 (§13.1).
3. **Read-only query tool** for cloud-tier models, if intent tools prove
   insufficient (§13.2).
4. **Ambiguity policy** in the tool layer: ask the model, ask the user, or pick
   the best (§13.3).
5. **Entity embedding**: name alone, or name with aliases (§13.4).
6. **Hub cap default**, and whether it is per relation (§13.5).
7. **`allowed` set cost** at 10^5 entries; cache keyed by kind and a write
   counter if needed (§13.6).
8. **Re-embedding** from `kg_node.body` after an embedder change (§13.7).
9. **Wrap an open store.** §6 lists `Graph.new(store, profile)`. Vecstolite
   0.8.0 does not expose whether a store is readonly, so only `Graph.open`
   exists. Add it if a caller needs to share a store it opened itself.
10. **Cross-space retrieval.** One `find` over several spaces of a file, each
    hit labelled by space.
11. **Promotion.** Copy a node, with its links to shared content, from one
    space to another, recording where it came from.
12. **Recency and confidence in scoring.** Profile weights for `last_used_at`
    and `confidence`, alongside `hop_decay`.
13. **Profile files from a directory.** Load project profiles from a folder,
    beside the built-ins (§5, "who defines profiles").
14. **Remove a source.** Retire a source's document and chunks, flagging
    citers, without ingesting empty content.
15. **Export shared content.** `export_markdown` writes one space; linked
    chunks appear only as edge targets. A content export, by source, may help.
16. **Compaction thresholds.** `COMPACT_MIN` (100) and `COMPACT_RATIO` (25%)
    are guesses; measure `compact` cost against store size and tune them.
17. **Windows CI.** The Makefile assumes a POSIX shell, and SQLite needs an
    import library on Windows (Vecstolite's CI builds one with MSVC). Add a
    Windows job once the targets run there, or a separate job without `make`.
18. **Minimum Crystal version.** CI pins 1.20 as the oldest version tested.
    Neither shard declares a `crystal:` requirement in `shard.yml`; add one
    once the oldest passing version is known.
