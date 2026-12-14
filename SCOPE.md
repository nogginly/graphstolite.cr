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

1. **`code` profile stress test.** Model a codebase (files, types, methods,
   calls) as a profile fed by a parser, and confirm the substrate needs no new
   table for deterministic, bulk-written sources.
2. **Full-text search.** An FTS5 index over `name` and `body` for exact-name
   recall, if the SQLite that crystal-sqlite3 links has FTS5.
3. **Re-embedding.** A changed embedder invalidates every vector, and
   Vecstolite refuses to open the store. Rebuild entries from `kg_node.body`
   and `name`, which is why the text is stored on the node.
4. **Entity embedding.** Embed a resolvable node's name alone, or with its
   aliases.
5. **Hub cap.** `HUB_CAP` (20 neighbours per node and hop) is a guess, and the
   same for every relation; measure, and consider a per-relation cap.
6. **`allowed` set cost.** `find` rebuilds the allowed entry set per query,
   unmeasured at 10^5 entries; a cache keyed by kind and a write counter is the
   likely fix.
7. **Recency and confidence in scoring.** Profile weights for `last_used_at`
   and `confidence`, alongside `hop_decay`.
8. **Compaction thresholds.** `maintain`'s 100 tombstones and 25% are guesses;
   measure `compact` cost against store size and tune them.
9. **Cross-space retrieval.** One `find` over several spaces of a file, each
   hit labelled by space.
10. **Promotion.** Copy a node, with its links to shared content, from one
    space to another, recording where it came from.
11. **Remove a source.** Retire a source's document and chunks, flagging
    citers, without ingesting empty content.
12. **Export shared content.** `export_markdown` writes one space; linked
    chunks appear only as edge targets. A content export, by source, may help.
13. **Profile files from a directory.** Load project profiles from a folder,
    beside the built-ins.
14. **Wrap an open store.** Only `Graph.open` exists, because Vecstolite does
    not expose whether a store is readonly. Add a constructor taking an open
    store if a caller needs to share one it opened itself.
15. **Guidance for harness authors**, from evaluation with real models:
    whether to resolve `Ambiguous` by asking the model, asking the user or
    picking the best; and whether a read-only query tool helps cloud-tier
    models beyond the intent tools.
