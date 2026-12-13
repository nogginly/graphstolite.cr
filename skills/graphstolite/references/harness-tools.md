# Exposing a graph to a model

Graphstolite defines no tools. A harness wraps `Graph` in tools shaped for its
models. This is a starting point to adapt.

## Tool set

| Tool | Calls | Arguments |
|---|---|---|
| `graph_describe` | `describe` | none |
| `graph_find` | `find` | `query`, optional `kinds`, `k`, `depth` |
| `graph_expand` | `expand` | `ids`, optional `rels`, `depth` |
| `graph_add` | `add` | `kind`, `name`, `body`, `links`, `supersedes` |
| `graph_link` | `link` | `src`, `rel`, `dst` |
| `graph_retire` | `retire` | `id`, optional `replaced_by` |

Keep the set small: small models degrade as tools multiply. Keep profile
creation, ingest and maintenance in the harness rather than the model's hands.

## Results

Return compact, id-first text so a model can cite ids in later calls:

```text
#42 Memory 0.83 [session:2026-12-05-a]
    The cache is SQLite only; Redis support was removed.
    mentions: #7 cache, #9 SQLite
#18 Chunk 0.71 [docs/cache-design.md] (stale: cited content changed)
    Backends compared: Redis needs a server process ...
```

`graph_add` should say what happened, so the model learns deduplication from
use: "created #12", "matched existing #7 cache; links added", or "ambiguous:
#7 cache, #9 caching layer; choose one, or add again with resolve false".

## Errors

Pass `ValidationError#hint` through unchanged. It names the valid choices,
which lets a model correct itself on the next call:

```text
relation 'uses' is not allowed from Memory to Entity. valid from Memory to Entity: mentions.
```

Report `NodeNotFound` as "no such node; find it again", without saying whether
it exists in another space.

## Instructions for the model

1. Call `graph_describe` once, then follow its guidance.
2. Call `graph_find` before `graph_add`, to avoid duplicates.
3. Add with `links` in the same call.
4. When something stops being true, add the new version with `supersedes`;
   never delete.
5. Use the profile's relation names; invent names only in an open profile.
6. Treat stale results as unverified.
7. Use the graph for recall and relationship questions; read files for
   line-level detail.
