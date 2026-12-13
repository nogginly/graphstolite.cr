# Design

> **Status: proposed design, implementation in progress.** This document
> describes the target. Parts not yet built are listed in
> [SCOPE.md](./SCOPE.md); a section here is revised when its implementation
> lands or when building it changes the design.

Depends on: Vecstolite `~> 0.8.1` (caller scopes and restricted search). See §2.

## 1. Purpose and scope

`graphstolite` is a Crystal shard that stores a property graph in the same
SQLite file as a Vecstolite `Store`, so that vector search and graph traversal
work over one set of nodes with one transaction. It serves agent harnesses
that need memory, knowledge, reference content and, later, code relationships.

Goals:

1. One generic substrate. Memory, research notes, reference documents and code
   structure are profiles on it, not separate code paths.
2. Atomic writes. A node, its embedding and its edges commit together or not at
   all.
3. Usable by small local models (27B and up) through a few tools with
   forgiving, self-correcting errors.
4. Inspectable. A person can export the graph as Markdown and run an integrity
   check.

Non-goals:

1. A query language (Cypher, SQL or otherwise) in the model-facing surface.
2. Graph algorithms beyond bounded neighbourhood expansion.
3. LLM calls inside the shard. Extraction and disambiguation are the caller's
   job; the shard returns candidates.
4. Concurrent writers. One `Graph` per store, serialised by the caller, as
   Vecstolite requires.

## 2. Vecstolite contract (0.8)

Requires Vecstolite `~> 0.8.1`. 0.8.0 released the extension points
(`a3fc6d5`, "Extension points: caller scopes and restricted search"); 0.8.1
encodes database paths in the SQLite connection URI, so absolute Windows paths
and paths containing `+`, `#`, `?` or `%` open the right file.

| Capability | Signature | Used for |
|---|---|---|
| Write transaction yielding a `Scope`; `add`, `bulk`, `delete` join it | `Store#transaction(& : Scope ->) : Nil` | atomic node, entry and edge writes; schema setup |
| Read transaction, allowed on readonly stores, joins an open transaction | `Store#read(& : Scope -> T) : T` | `find`, `expand`, `verify` |
| Caller SQL | `Scope#exec`, `query`, `query_one`, `query_one?`, `scalar`; positional args or `args:` | all `kg_*` access |
| Batch add returning ids | `Store#bulk(& : Batch ->) : Array(Int64)` | `ingest` |
| Restricted search with exact routing | `search_vector(vector, k, ef_search, allowed : Set(Int64)?)` | kind-restricted retrieval, entity resolution |
| Routing predicate | `Store#exact_search?(size) : Bool` | diagnostics; tests that resolution takes the exact branch |
| Caller-supplied embedding | `add(text, vector:)`, `Batch#add(..., vector:)` | embedding outside the write lock |

Rules the shard must follow, from the 0.8.0 README:

1. **Reads are enforced read-only** with `PRAGMA query_only`. Nothing inside
   `read` may write, including `last_used_at` updates; those go in a separate
   `transaction` after the read (§7).
2. **A store error poisons the transaction** even if rescued. Pre-check
   constraints (duplicate aliases, `ukey`, missing nodes) before writing.
3. **A rollback after `add` or `bulk` rebuilds the whole index.** Validate and
   resolve before the first store write, so most failures cost no rebuild.
4. **`compact!` and `close` raise inside a block**, and a write from another
   fibre while a block is open raises. `maintain` and `close` run outside
   scopes; one `Graph` is used from one fibre.
5. **Foreign keys** into `vecsto_entries` use `ON DELETE SET NULL` (§4).
6. **Tombstoned keys are not released yet** (open in Vecstolite's `SCOPE.md`).
   The shard does not use entry keys, so this does not affect it.

**Isolation.** All calls to the table above go through
`src/graphstolite/adapter.cr`.

## 3. Architecture

```mermaid
flowchart TD
    TL["Tools and skill (harness)"]
    GR["Graphstolite::Graph"]
    PR["Profile: kinds, relations, scoring, guidance"]
    AD["adapter.cr: the only Vecstolite-facing file"]
    VS["Vecstolite::Store"]
    DB[("SQLite file: vecsto_* and kg_*")]

    TL --> GR
    PR --> GR
    GR --> AD
    AD --> VS
    VS --> DB
    AD -. "Scope" .-> DB

    style AD stroke:#d97706,stroke-width:3px
```

Orange border: the boundary that depends on the unconfirmed contract.

Layers:

1. **Substrate.** Tables, validity, provenance, hybrid retrieval, expansion,
   verification, export. Knows nothing about what a "memory" is.
2. **Profile.** Declarative vocabulary and policy: kinds, relations, how
   duplicates are matched, scoring weights, guidance text.
3. **Tools and skill.** The model-facing surface, described in §8.

## 4. Data model

```sql
CREATE TABLE kg_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE kg_space (name TEXT PRIMARY KEY, profile TEXT, created_at INTEGER NOT NULL);
CREATE TABLE kg_source (
  id INTEGER PRIMARY KEY, uri TEXT NOT NULL UNIQUE,
  content_hash TEXT NOT NULL, ingested_at INTEGER NOT NULL
);
CREATE TABLE kg_node (
  id INTEGER PRIMARY KEY AUTOINCREMENT, space TEXT REFERENCES kg_space(name),
  kind TEXT NOT NULL, name TEXT, body TEXT, props TEXT,
  ukey TEXT, content_hash TEXT,
  entry_id INTEGER UNIQUE REFERENCES vecsto_entries(id) ON DELETE SET NULL,
  source_id INTEGER REFERENCES kg_source(id),
  confidence REAL, stale INTEGER NOT NULL DEFAULT 0,
  valid_from INTEGER NOT NULL, valid_to INTEGER,
  last_used_at INTEGER,
  UNIQUE (source_id, ukey)
);
CREATE TABLE kg_alias (
  node_id INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE,
  alias TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY (alias, node_id)
);
CREATE TABLE kg_edge (
  id INTEGER PRIMARY KEY AUTOINCREMENT, space TEXT REFERENCES kg_space(name),
  src INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE, rel TEXT NOT NULL,
  dst INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE,
  props TEXT, weight REAL, source_id INTEGER REFERENCES kg_source(id),
  valid_from INTEGER NOT NULL, valid_to INTEGER
);
CREATE TABLE kg_vocab (
  space TEXT NOT NULL REFERENCES kg_space(name),
  type TEXT NOT NULL CHECK (type IN ('kind', 'relation')),
  name TEXT NOT NULL, first_seen INTEGER NOT NULL, uses INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (space, type, name)
);
CREATE INDEX kg_edge_src ON kg_edge(src, rel);
CREATE INDEX kg_edge_dst ON kg_edge(dst, rel);
CREATE INDEX kg_node_kind ON kg_node(space, kind, valid_to);
CREATE INDEX kg_node_source ON kg_node(source_id);
```

```mermaid
erDiagram
    vecsto_entries {
        INTEGER id PK
        TEXT text "nulled when tombstoned"
        INTEGER deleted
    }
    kg_node {
        INTEGER id PK "stable handle for callers"
        TEXT kind
        TEXT body "source of truth for text"
        INTEGER entry_id FK "nullable, SET NULL on purge"
        INTEGER valid_to "null while live"
    }
    kg_edge {
        INTEGER id PK
        INTEGER src FK
        TEXT rel
        INTEGER dst FK
        INTEGER valid_to
    }
    kg_source {
        INTEGER id PK
        TEXT uri UK
        TEXT content_hash
    }
    kg_alias {
        INTEGER node_id FK
        TEXT alias
    }
    vecsto_entries ||--o| kg_node : "entry_id"
    kg_source ||--o{ kg_node : "owns"
    kg_node ||--o{ kg_edge : "src and dst"
    kg_node ||--o{ kg_alias : "has"
```

Rules:

1. **The node id is the caller's handle.** The entry id is internal and changes
   whenever a node's embedded text changes, because a new vector means a new
   index position.
2. **`body` is the source of truth for text.** A tombstoned entry loses its
   text immediately, so history must not depend on it.
3. **Nodes without an embedding policy have no entry.** Documents and bridge
   entities may be graph-only.
4. **Validity, not deletion.** Retiring sets `valid_to` and tombstones the
   entry. Edges are retired the same way. Nothing is deleted except by source
   replacement (§10).
   Retiring a node retires every edge touching it. The one exception is the
   `supersedes` edge added by a replacement, which stays live so history can
   be walked from the current node.
5. **A source owns what it produced.** `source_id` on nodes and edges is the
   unit of invalidation.
6. **The table prefix is `kg_`**, independent of the shard's name, because it is
   persisted in files.
7. **Spaces own structure; the content layer owns content.** A space is a
   named graph in the file (`kg_space`). Its nodes and edges carry its name.
   Sources, documents and chunks belong to the content layer and have `space`
   null. The content layer alone creates, updates and retires content, and
   only it tombstones content entries. A space sees its own nodes and edges
   plus all content, never another space's. A space edge may point into
   content, but not into another space, and not from content to content.
   Moving a node between spaces is a copy (promotion), not a link. See §9.
8. **Schema setup.** On open, `graphstolite` checks `kg_meta.version`. If
   absent or older, it runs its DDL (or migration) inside one
   `Store#transaction` and writes the version last. A newer version, or a
   missing or older one on a readonly store, raises.

## 5. Profiles

A profile is a YAML file, described by the JSON Schema in
`schemas/profile.schema.json`, bound to one space and stored in that space's
`kg_space.profile` column, so a file describes itself. Different spaces in one
file may use different profiles, for example a strict `memory` profile for
curated knowledge and the `open` profile for provisional extraction.

```yaml
name: memory
version: 1
strict: true
kinds:
  Memory:   { embed: body }
  Fact:     { embed: body }
  Entity:   { embed: name, resolve_by: [name, alias], match: 0.85, ambiguous: 0.70 }
  Document: { embed: none }
  Chunk:    { embed: body }
relations:
  mentions:   { from: [Memory, Fact, Chunk], to: [Entity] }
  cites:      { from: [Memory, Fact], to: [Chunk, Document] }
  related_to: { from: [Entity], to: [Entity] }
  part_of:    { from: [Chunk], to: [Document] }
  next:       { from: [Chunk], to: [Chunk] }
  supersedes: { from: [Memory, Fact], to: [Memory, Fact], traverse: false }
scoring: { hop_decay: 0.5 }
guidance: |
  Store one idea per Memory, and durable truths as Facts.
  Link each to every Entity it concerns with `mentions`.
  When something stops being true, add the new version with `supersedes`;
  never delete.
```

Behaviour:

1. `embed`: `none`, `name`, `body` or `name_body`. Decides what text becomes the
   entry. A kind that embeds its name refuses a node without one. Kinds not
   declared (open profiles) embed the body, else the name. `update` keeps the
   entry when the embedded text does not change.
2. `resolve_by`, `match` and `ambiguous`: `add` first looks for a live node of
   the same kind in the same space, by exact name or alias (case-insensitive),
   then by embedding similarity. At or above `match` it returns `Matched`, and
   adds the call's links to that node without repeating existing edges; the
   node's name, body and props are not changed. Candidates between `ambiguous`
   and `match` return `Ambiguous` and nothing is written. `resolve: false` or
   `supersedes:` always create. Kinds without `resolve_by` are never resolved
   by `add`.
   A link may name its target instead of giving an id. The name is resolved
   the same way, or by exact name alone for kinds without `resolve_by`, and the
   node is created if nothing matches. Its kind comes from the link, or from
   the relation when that allows exactly one target kind. An ambiguous name
   raises a `ValidationError` listing the candidates. Repeated names in one
   call become one node.
3. `strict: true` refuses undeclared kinds and relations, and relations between
   kinds a relation does not list, with a `ValidationError` whose `hint` lists
   the valid choices. Undeclared names are refused before anything is
   embedded. `strict: false` accepts them and counts each in `kg_vocab`, per
   space, so a person can review what a model invented and promote it.
4. `traverse: false` holds a relation back from retrieval unless named.
   `supersedes` is always held back.
5. `scoring.hop_decay` multiplies a reached node's score per hop.
6. Binding: a space without a stored profile uses the built-in `open`
   profile. Binding a profile stores it. Changing a stored profile may add
   kinds and relations, and flip `strict`; removing one still used by live
   rows of the space is refused. A readonly store cannot change a profile.
7. `describe` returns the profile name, strictness, live counts per kind and
   relation, and the guidance, for `graph_describe`.

Built-in profiles:

| Profile | Kinds | Purpose |
|---|---|---|
| `memory` | Memory, Fact, Entity, Document, Chunk | session memory, knowledge, references |
| `research` | Source, Claim, Question, Method | claims, evidence, contradictions |
| `open` | any (`strict: false`) | exploration; model-defined vocabulary |
| `code` | File, Module, Type, Method | deterministic extraction, validation profile |

## 6. API

```cr
module Graphstolite
  record Node, id : Int64, kind : String, name : String?, body : String?,
    props : JSON::Any?, source : String?, valid_from : Int64, valid_to : Int64?, stale : Bool
  record Edge, id : Int64, src : Int64, rel : String, dst : Int64,
    props : JSON::Any?, valid_from : Int64, valid_to : Int64?
  record Link, rel : String, to : Int64 | String, props : JSON::Any? = nil, kind : String? = nil
  record Hit, node : Node, score : Float64, hops : Int32, reason : String
  record Subgraph, nodes : Array(Node), edges : Array(Edge), truncated : Bool

  record Created, node : Node
  record Matched, node : Node, score : Float64
  record Ambiguous, candidates : Array(Node)
  alias AddResult = Created | Matched | Ambiguous

  class ValidationError < Exception
    getter hint : String
  end

  # A handle on one space. Handles on one store share it; closing one closes all.
  class Graph
    # Opens or creates the store, sets up the `kg_*` tables, and returns a
    # handle on *space* (default "default") bound to *profile*.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder,
                  readonly : Bool = false, space : String = "default", profile : Profile? = nil) : Graph
    def self.open(..., &)

    # Another space in the same store.
    def space(name : String, profile : Profile? = nil) : Graph
    def spaces : Array(String)

    def describe : Description

    # Get-or-create for kinds with `resolve_by`; plain insert otherwise. A string
    # `Link#to` is resolved by name and created if absent. Atomic.
    def add(kind : String, name : String? = nil, body : String? = nil,
            props : JSON::Any? = nil, links : Array(Link) = [] of Link,
            source : String? = nil, supersedes : Int64? = nil,
            aliases : Array(String) = [] of String, resolve : Bool = true) : AddResult
    def alias(id : Int64, name : String) : Nil

    def link(src : Int64, rel : String, dst : Int64, props : JSON::Any? = nil) : Edge
    def get(id : Int64) : Node?

    # Hybrid retrieval: vector seeds restricted to `kinds`, optional expansion.
    def find(query : String, kinds : Array(String)? = nil, k : Int32 = 5,
             depth : Int32 = 0, include_retired : Bool = false) : Array(Hit)

    def expand(ids : Array(Int64), rels : Array(String)? = nil,
               depth : Int32 = 1, limit : Int32 = 50) : Subgraph

    # In-place correction: same node id, new entry, no history.
    def update(id : Int64, body : String) : Node

    # Ends validity of a node and its edges; keeps body. `replaced_by` adds a `supersedes` edge.
    def retire(id : Int64, replaced_by : Int64? = nil) : Nil

    def ingest(uri : String, content : String, title : String? = nil) : IngestReport
    def verify(owns_all_entries : Bool = true) : Array(Violation)
    def maintain : MaintenanceAdvice
    def compact : Nil
    def export_markdown(io : IO, include_retired : Bool = false) : Nil
    def close : Nil
  end
end
```

`update` and `supersede` are different operations. Use `update` for a typo or a
changed reference chunk, where history is noise. Use `add(supersedes:)` when a
fact stops being true and the change itself is knowledge.

## 7. Retrieval

```mermaid
flowchart TD
    Q["find(query, kinds, k, depth)"] --> EM["embed query, outside any lock"]
    EM --> AL["allowed set: live nodes of requested kinds that have an entry"]
    AL --> SV["search_vector(query, seeds, allowed)"]
    SV --> MP["map entry ids to nodes"]
    MP --> D{{"depth > 0?"}}
    D -- no --> RK["score: similarity, hop bonus, recency, confidence"]
    D -- yes --> EX["expand over traverse relations, capped per node"]
    EX --> RK
    RK --> B{{"node has a body?"}}
    B -- no --> BR["bridge only, not returned"]
    B -- yes --> TR["trim to k and token budget"]
    TR --> OUT["hits with reason and provenance"]
```

1. The query embedding, the `allowed` set build, the vector search and the
   expansion run inside one `Store#read`, so they see one state.
2. Seeds must score above `min_similarity` (default 0). A vector search always
   returns its nearest entries, so without a floor unrelated nodes become seeds.
3. Expansion is a breadth-first walk in Crystal, one query per node and hop,
   in both directions, over edges of the handle's space and shared content.
   Retired nodes are not reached unless `include_retired` is set. History
   relations (`supersedes`) are followed only when named.
4. Each node contributes at most `HUB_CAP` (20) neighbours per hop, newest
   edges first, so a hub entity cannot return every node that mentions it. A
   per-node cap is awkward in a recursive CTE, which is why the walk is in
   Crystal.
5. A reached node scores its originating seed's similarity times `HOP_DECAY`
   (0.5) per hop. Profiles may replace these weights (§5 `scoring`).
6. A `reason` string explains each hit ("similar 0.83", "mentions #7", "next
   of #12") so a model can judge relevance without a second call.
7. `last_used_at` is updated in one write after the read, not during it, so
   retrieval works on readonly stores, where it is skipped.

## 8. Tools and skill

Graphstolite defines no tools. A harness defines its own, shaped for its
models, on top of the `Graph` API. This section is guidance for harness
authors; the skill in `skills/graphstolite/` carries the same advice.

Six tools for models, one for the harness:

| Tool | Maps to | Notes |
|---|---|---|
| `graph_describe` | `describe` | kinds, relations, counts, profile guidance. Called once per session. |
| `graph_find` | `find` | `query`, optional `kinds`, `k`, `depth` |
| `graph_expand` | `expand` | `ids`, optional `rels`, `depth` |
| `graph_add` | `add` | `kind`, `name`, `body`, `links`, `supersedes`. Reports matched, created or ambiguous. |
| `graph_link` | `link` | explicit relation between two ids |
| `graph_retire` | `retire` | never deletes |
| `graph_create` (harness only) | `Graph.open` with a profile | cloud tier or user approval |

There is no raw query tool in version 1.

Error messages teach the correction:

```
unknown relation 'uses' between Memory and Entity.
valid from Memory to Entity: mentions.
```

Result format is compact and id-first, so a model can cite ids in later calls:

```
#42 Memory 0.83 [session:2026-12-05-a]
    The cache is SQLite only; Redis support was removed.
    mentions: #7 cache, #9 SQLite, #8 Redis
#18 Chunk 0.71 [docs/cache-design.md#2]
    Backends compared: Redis needs a server process ...
    next: #19
```

`graph_add` always states what it did ("matched existing #7 cache, no new node")
so the model learns the deduplication behaviour from use.

**Skill (generic; profile advice comes from `graph_describe`):**

1. Call `graph_describe` once, then follow its guidance.
2. Call `graph_find` before `graph_add`, to avoid duplicates.
3. Add with `links` in the same call.
4. Retire superseded items; never delete.
5. Use the profile's relations; do not invent names unless the profile is open.
6. Use the graph for relationship and recall questions. Read files for line-level
   questions.

Tool sets, their definitions and model tiers are the harness's choice.

## 9. Files and spaces

**Spaces** share one file, one embedder and one vector index. Use separate
spaces in one file when graphs share content but differ in owner, lifecycle or
strictness, or when one must be dropped or rebuilt without touching the other:

1. Code structure (generated, rebuilt on change) beside project knowledge
   (curated, superseded). A memory can cite a symbol, and a re-parse can flag
   it stale, in one transaction.
2. Provisional extraction (open profile, noisy) beside a curated graph
   (strict). Reviewed nodes are promoted by copying.
3. Two readings of one corpus, such as claims and evidence beside
   bibliographic links.

Graphs that only differ in vocabulary belong in one space with more kinds.

**Files** separate what shares nothing. A harness typically opens two: a
project file in the project directory and a user file in the user's
configuration directory. `find` across files is the harness's merge of two
`find` calls, each hit labelled by file. Separate files also allow a different
embedder or dimension, because a Vecstolite store records and enforces its
embedder.

Every search restricts its `allowed` set to the handle's space plus content,
so spaces never see each other's entries in vector results either.

## 10. Staleness and maintenance

```mermaid
flowchart TD
    I["ingest(uri, content)"] --> H{{"source hash unchanged?"}}
    H -- yes --> NO["no-op"]
    H -- no --> CH["chunk content, hash each chunk"]
    CH --> RD["read stored chunk hashes for this source"]
    RD --> DF["diff by chunk key"]
    DF --> EMB["embed only new and changed chunks, outside any lock"]
    EMB --> TX["one transaction"]
    TX --> C{{"chunk state?"}}
    C -- unchanged --> K["keep node, entry and edges"]
    C -- changed --> U["update body, replace entry, keep node id"]
    C -- new --> A["insert node and entry"]
    C -- gone --> G["retire node and its edges, mark citing nodes stale"]
    K --> L["relink next and part_of"]
    U --> L
    A --> L
```

1. **The source is the unit of invalidation.** Each source stores a content
   hash. A matching hash makes `ingest` a no-op.
2. **Chunk-level diff.** New chunks are paired with stored ones in two passes:
   first by identical text (each stored chunk used once, so moved chunks keep
   their ids), then, between consecutive identical pairs, the remaining chunks
   in order, which are taken as edited in place. Unchanged and moved chunks
   keep their node, entry and edges, so citations survive a re-ingest. Edited
   chunks keep their node id and get a new entry. Unpaired new chunks are
   added; unpaired stored chunks are retired with their edges. The `next`
   chain is rebuilt each time. Only new and edited texts are embedded, before
   the write transaction.
3. **Citing nodes are flagged, not deleted.** A live node of any space with an
   edge into an edited or retired chunk gets `stale = 1`. Edges into an edited
   chunk stay live; edges into a retired one are retired. `find` returns the
   flag, and the model decides whether to trust the memory. `update` clears it.
   This is the one place the content layer writes to space nodes.
4. **The caller chunks.** `ingest(uri, chunks)` takes chunks the caller split,
   as any `Indexable(String)`,
   because good boundaries depend on the content (headings, functions, pages)
   and the harness knows what it is ingesting. `ingest(uri, content)` splits
   plain text into paragraphs as a convenience. Boundaries should follow
   structure, not size: pairing is by text, so fixed-size windows turn a
   one-word edit into a change to every later chunk.
5. **Programmatic sources reuse the rule.** A code profile re-parses a changed
   file and replaces that source's nodes the same way, with no chunk step.
6. **Compaction.** Retiring, updating and re-ingesting tombstone entries.
   `maintain` reports live and tombstoned entries and recommends compaction
   when tombstones are at least 100 and at least 25% of all entries. It never
   compacts; `compact` does, for the whole file, when the caller chooses,
   because Vecstolite's `compact!` rebuilds the whole index.

## 11. Verification and testing

`verify` returns violations across the whole file, one per broken rule with
the ids involved; it is the oracle for the specs and for runtime diagnostics:

1. `dangling_edge`: no edge names a missing node.
2. `dead_entry` and `retired_entry`: a live node's entry exists and is live;
   a retired node has none.
3. `missing_entry`: every live node of a kind its profile embeds, and every
   live chunk, has an entry.
4. `orphan_entry`: every live entry belongs to a live node. Skipped with
   `owns_all_entries: false` when the file is shared with other layers.
5. `edge_to_retired`: no live edge touches a retired node, except
   `supersedes`.
6. `cross_space_edge`: an edge stays within its space and shared content.
7. `undeclared`: under a strict profile, every live kind and relation is
   declared (a profile can become strict after names were used).

Specs:

0. Setup: a fresh file gets `kg_*` tables and a version; reopening is a no-op;
   a readonly open of a file without them raises.

1. Atomicity: a raise after `add` and before `link` leaves no node, entry or
   edge, and search still works. A lookup failure before any store write
   rolls back without an index rebuild.
2. Resolution: exact, alias, vector-matched and ambiguous cases.
3. Supersede and update: history kept for one, entry replaced for the other.
4. Ingest: re-ingest with one changed chunk keeps the other chunks' node ids
   and edges.
5. Compaction: `compact!` after retirements leaves `verify` empty.
6. Retrieval: a seeded corpus with expected top-k, run with and without
   `kinds`.
7. Readonly: `find` and `expand` work on a readonly store.
8. Profile changes: additions accepted, removal of a used kind refused.

Evaluation against models, run on scripted scenarios (remember, supersede,
ingest then recall, entity-resolution traps):

1. Tool-call validity rate and recovery rate after an error message.
2. Duplicate-entity rate after a fixed script.
3. Recall of the expected node in the top `k`.
4. Tokens per task against a baseline that reads files or notes directly.

Run on one local model of 27B or larger and one cloud model. Acceptance
thresholds are set after the first run, not before.

## 12. Build order

| Step | Deliverable | Exit criterion |
|---|---|---|
| 0 | Shard skeleton pinned to Vecstolite 0.8.0; adapter and `kg_*` setup | setup spec passes |
| 1 | Schema, adapter, `add` (no resolution), `link`, `get`, `retire`, `verify` | specs 1, 3, 5 |
| 2 | `find` with `allowed`, `expand`, scoring | specs 6, 7 |
| 3 | Profiles, resolution, strict validation, teaching errors | specs 2, 8 |
| 4 | `ingest` with chunk diff, staleness | spec 4 |
| 5 | Tools, skill, model evaluation | evaluation metrics recorded |
| 6 | `code` profile as a stress test | substrate unchanged, or the change recorded |

Step 6 exists to test the abstraction. If code needs a new table, the substrate
is wrong somewhere.

## 13. Open questions

1. **Full-text.** Add an FTS5 index over `name` and `body` for exact-name
   recall? Depends on FTS5 being compiled into the SQLite that `crystal-sqlite3`
   links.
2. **Raw read access.** Offer a read-only query tool to cloud-tier models later?
   Deferred until evaluation shows intent tools are insufficient.
3. **Ambiguity handling.** The shard returns candidates; the tool layer must
   decide whether to ask the model, the user, or pick the best. Needs
   evaluation evidence.
4. **Entity embedding.** Embed an entity's name alone, or name with aliases?
5. **Hub cap.** Default neighbour cap per node, and whether it is per relation.
6. **`allowed` cost.** Rebuilding the allowed set per query at 10^5 entries is
   unmeasured; a cached set keyed by kind and write counter is the likely fix.
7. **Embedder changes.** A changed embedder invalidates every vector.
   Vecstolite refuses to open; `graphstolite` needs a re-embed path from
   `kg_node.body`, which is why `body` is stored.
