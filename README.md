# Graphstolite

[![CI](https://github.com/nogginly/graphstolite.cr/actions/workflows/ci.yml/badge.svg)](https://github.com/nogginly/graphstolite.cr/actions/workflows/ci.yml)

A knowledge graph embedded vector store _shard_ for Crystal, backed by Vecstolite.

> See [DISCLOSURE.md](./DISCLOSURE.md) for how AI is used in this project.

Graphstolite keeps a property graph (typed nodes, typed edges) in the same
SQLite file as a [Vecstolite](https://github.com/nogginly/vecstolite.cr) vector
store. You find nodes by meaning, then follow their relationships, in one
consistent store with no server. It is built for agent memory, project
knowledge and reference documents: things an agent should be able to recall,
relate and correct.

- **One file.** Nodes, edges and embeddings commit together or not at all.
- **Meaning plus structure.** `find` searches by similarity, then expands
  along edges to related nodes.
- **History, not deletion.** Facts that stop being true are superseded and
  kept, not overwritten.
- **Vocabulary you define.** A profile declares the kinds and relations a
  graph allows, and refusals say what would be valid.
- **Reference content that stays honest.** Re-ingesting a changed document
  keeps unchanged passages and flags anything that cited a passage that
  changed.

Status: pre-1.0; the API may change. Requires Vecstolite `~> 0.8.1`.

## Installation

1. Add the dependency to your `shard.yml`:

```yml
dependencies:
  graphstolite:
    github: nogginly/graphstolite.cr
    version: "~> 0.1.0"
```

2. Run `shards install`

## Usage

### Quick start

From [`samples/quickstart.cr`](./samples/quickstart.cr):

```crystal
require "graphstolite"

path = File.join(Dir.tempdir, "graphstolite-quickstart.db")
embedder = Vecstolite::LexicalEmbedder.new(256) # offline; use a semantic embedder in real use
profile = Graphstolite::Profile.builtin("memory")

Graphstolite::Graph.open(path, embedder, profile: profile) do |graph|
  cache = graph.add("Entity", name: "cache").as(Graphstolite::Created).node
  graph.add("Memory", body: "We use SQLite for the cache because the agent runs offline",
    links: [Graphstolite::Link.new("mentions", cache.id)])

  hit = graph.find("why sqlite for the cache", kinds: ["Memory"], k: 1).first
  puts "found ##{hit.node.id} #{hit.node.kind} (#{hit.reason}): #{hit.node.body}"

  graph.expand([hit.node.id]).edges.each do |edge|
    puts "linked: ##{edge.src} #{edge.rel} ##{edge.dst} (#{graph.get(edge.dst).try(&.name)})"
  end
end
```

```text
found #2 Memory (similar 0.73): We use SQLite for the cache because the agent runs offline
linked: #2 mentions #1 (cache)
```

### How it fits together

```mermaid
flowchart TD
    APP["Your code or agent harness"]
    subgraph G["Graphstolite"]
        SP["Graph: a handle on one space"]
        PR["Profile: kinds, relations, embedding, resolution"]
        CL["Shared content: ingested documents and chunks"]
    end
    VS["Vecstolite: embeddings and vector index"]
    DB[("one SQLite file")]

    APP --> SP
    PR --> SP
    SP --> CL
    SP --> VS
    CL --> VS
    VS --> DB
    SP --> DB

    style SP stroke:#2563eb,stroke-width:3px
```

### Concepts

- **Node**: a `kind` (such as `Memory` or `Entity`), an optional `name` and
  `body`, optional JSON `props`, and a source. The profile decides whether the
  name, the body, both or neither is embedded for search.
- **Edge**: a typed relation (`mentions`, `cites`) from one node to another.
- **Space**: a named graph in the file. `Graph.open` returns a handle on one
  space (`"default"` unless named), and `graph.space("other")` opens another.
  A space never sees another space's nodes.
- **Shared content**: documents and chunks written by `ingest`. Every space
  sees them and may link to them; only ingest changes them.
- **Profile**: one per space. It lists allowed kinds and relations, what each
  kind embeds, and how duplicates are recognised.
- **Validity**: nothing is deleted. `retire` ends a node's validity and keeps
  its text; `supersedes` links a new version to the old one.

### Adding, resolving and correcting

Kinds whose profile sets `resolve_by` (such as `Entity`) are matched against
existing nodes by name, alias or similarity, so the same thing is not created
twice. From [`samples/memory.cr`](./samples/memory.cr):

```crystal
# Entities resolve by name, so a second add returns the first node.
puts "first add:  #{graph.add("Entity", name: "cache").class.name}"
result = graph.add("Entity", name: "Cache")
puts "second add: #{result.class.name} ##{result.as(Graphstolite::Matched).node.id}"

# A link may name its target; "mentions" only targets Entity, so the kind is implied.
old = graph.add("Memory", body: "The cache runs on Redis",
  links: [Graphstolite::Link.new("mentions", "cache")]).as(Graphstolite::Created).node

# The fact changed: add the new version and retire the old one, keeping both.
new = graph.add("Memory", body: "The cache runs on SQLite; Redis was removed", supersedes: old.id,
  links: [Graphstolite::Link.new("mentions", "cache")]).as(Graphstolite::Created).node
```

`add` returns one of three results:

| Result | Meaning | What to do |
|---|---|---|
| `Created` | A new node was written. | Use `node.id`. |
| `Matched` | An existing node matched; the call's links were added to it. | Use `node.id`; its body was not changed. |
| `Ambiguous` | Several existing nodes are close; nothing was written. | Pick one of `candidates`, or call again with `resolve: false`. |

Use `update` to correct a node in place, with no history kept, and
`add(supersedes:)` when the change is itself worth remembering.

### Profiles

Three profiles are built in: `memory` (Memory, Fact, Entity), `research`
(Source, Claim, Question, Method) and `open` (accepts any names and records
them for review). `memory` and `research` also declare the shared `Document`
and `Chunk` kinds, so their nodes can cite ingested content. A space without a
profile uses `open`.

A profile is YAML. From [`samples/profile.cr`](./samples/profile.cr):

```yaml
name: recipes
kinds:
  Recipe:     { embed: body }
  Ingredient: { embed: name, resolve_by: [name, alias] }
relations:
  uses: { from: [Recipe], to: [Ingredient] }
guidance: One Recipe per dish; link each ingredient with `uses`.
```

A strict profile refuses names it does not declare, and the error's `hint`
says what would be valid:

```text
refused: valid kinds: Recipe, Ingredient.
refused: valid relations: uses.
refused: no relation is allowed from Ingredient to Recipe.
```

[`schemas/profile.schema.json`](./schemas/profile.schema.json) describes the
format for editors; add this first line to a profile file for completion and
validation:

```yaml
# yaml-language-server: $schema=https://raw.githubusercontent.com/nogginly/graphstolite.cr/main/schemas/profile.schema.json
```

### Reference content

`ingest` stores a document as chunks in shared content. You choose how to
split it; split on the content's structure (headings, functions, pages), not
on fixed sizes, so that an edit changes only the chunks it touches.
`ingest(uri, text)` splits plain text into paragraphs.

Re-ingesting compares with what is stored: unchanged and moved chunks keep
their ids, edited chunks keep their ids with new text, and nodes in any space
that cite a changed or removed chunk are flagged `stale`. From
[`samples/reference.cr`](./samples/reference.cr):

```text
first ingest: added 3
re-ingest: kept 2, changed 1, stale 1
chunk #3 now reads: Entries expire after ten minutes.
fact #5 stale? true
after update, stale? false
```

### Finding

`find` searches by meaning, restricted to the handle's space plus shared
content, and can follow edges outward from what it finds:

```mermaid
flowchart TD
    Q["find(query, kinds, k, depth)"] --> E["embed the query"]
    E --> S["search live nodes of those kinds in this space and shared content"]
    S --> F{{"similarity above min_similarity?"}}
    F -- no --> D["dropped"]
    F -- yes --> X{{"depth > 0?"}}
    X -- no --> R["rank and return k hits, each with a reason"]
    X -- yes --> W["walk edges, at most 20 neighbours per node, scores decaying per hop"]
    W --> R

    style F stroke:#d97706,stroke-width:3px
    style X stroke:#d97706,stroke-width:3px
```

Each `Hit` carries a score and a `reason` ("similar 0.73", "mentions #7").
`expand` returns the neighbourhood of given nodes as nodes and edges.
`supersedes` edges are followed only when named, so history does not leak into
recall.

### Spaces or files?

Use **spaces in one file** when graphs share reference content but differ in
owner, lifecycle or strictness: curated knowledge beside provisional notes, or
a generated code map beside project decisions. Use **separate files** when
they share nothing, such as a project graph and a user graph, or when they
need different embedders. See [`samples/spaces.cr`](./samples/spaces.cr).

### Maintenance

- `verify` checks the file's integrity rules and returns any violations.
- `maintain` reports tombstoned embeddings left by retiring, updating and
  re-ingesting, and says when compaction is worthwhile.
- `compact` runs compaction, which rebuilds the vector index. Call it when
  `maintain` recommends it.
- `export_markdown` writes a space as Markdown for people to read.

See [`samples/maintenance.cr`](./samples/maintenance.cr).

### Embedders

The samples and specs use Vecstolite's `LexicalEmbedder`, which matches words,
not meaning, and needs no model. Real use needs a semantic embedder; see
Vecstolite for the options. Resolution thresholds (`match`, `ambiguous`) depend
on the embedder, so check them against yours before relying on deduplication.

### Samples and API docs

[`samples/`](./samples) has six short programs, one idea each; run them with
`make run-samples`. `make docs` generates API documentation in `docs/`. For
agents, the skill in [`skills/graphstolite/`](./skills/graphstolite) covers
the same ground as a working guide.

## Development

See [DEVELOPMENT.md](./DEVELOPMENT.md) for how to build, run the samples, and understand the internals.

## Contributions, by invitation!

*With apologies*, at this time contributions are *by invitation only* and limited to people I know and see often.

These are early days for _Graphstolite_ and I am busy with family and work.

At this time I want to work on this at a manageable pace.
