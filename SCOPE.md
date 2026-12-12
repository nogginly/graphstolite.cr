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

Implementation, in order. Section numbers refer to [DESIGN.md](./DESIGN.md).

1. **Profiles** (§5): loading, strict validation, teaching errors, `kg_vocab`.
   One profile per space, stored in `kg_space.profile`. `Graph.open` and
   `Graph#space` gain a `profile` argument here, and the profile's `embed`
   policy replaces the interim rule (body, else name). Profile `scoring` and
   `traverse` replace `HOP_DECAY` and the default relation set in retrieval.
2. **Resolution** (§5): exact, alias, vector and ambiguous matches.
   `Link#to` also accepts a name here, resolved or created.
3. **Ingest** (§10): chunk diff and staleness. Ingest is the content layer
   (§4 rule 7): it alone writes content nodes and their edges, with `space`
   null. Staleness flags citing nodes in every space. Add a `find` spec
   that returns shared content, which needs ingested chunks with entries.
4. **Maintenance** (§11): `verify`, `maintain`, `export_markdown`.
5. **Tool layer and skill** (§8).
6. **CI workflow** using `make`.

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
