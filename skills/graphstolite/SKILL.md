---
name: graphstolite
description: Write Crystal code that uses the Graphstolite shard to store, relate, recall and maintain knowledge as a graph in a Vecstolite SQLite file. Use when adding agent memory, project knowledge or reference documents to a Crystal program or agent harness with Graphstolite, when designing a Graphstolite profile, or when writing tool prompts that expose a Graphstolite graph to a model.
---

# Graphstolite

Graphstolite keeps a property graph (typed nodes and edges) in the same SQLite
file as a Vecstolite vector store. Code finds nodes by meaning with `find`, then
follows relationships with `expand`. Writes are atomic, history is kept rather
than deleted, and a profile defines what a graph may contain.

The runnable samples in `samples/` show each workflow below end to end. The
API docs (`make docs`) list every method and record.

## Before writing code

1. **Choose files and spaces.**
   - One file per scope that shares nothing: typically a project file and a
     user file. Files may use different embedders.
   - Several spaces in one file when graphs share ingested reference content
     but differ in owner, lifecycle or strictness (curated beside
     provisional, generated beside hand-written).
2. **Choose a profile per space.** Start from a built-in: `memory` (Memory,
   Fact, Entity), `research` (Source, Claim, Question, Method) or `open`
   (anything, recorded for review). Write a custom one when the domain has
   its own nouns; see `references/profiles.md`.
3. **Choose an embedder.** `Vecstolite::LexicalEmbedder` is for tests and
   samples only; it matches words, not meaning. Use a semantic embedder in
   real use, and check resolution thresholds against it.

## Opening

```crystal
profile = Graphstolite::Profile.builtin("memory")
Graphstolite::Graph.open(path, embedder, profile: profile) do |graph|
  scratch = graph.space("scratch") # another space, same store
end
```

- Passing a profile stores it for the space; later opens without one reuse it.
- Handles from `space` share one store: closing any closes all.
- `readonly: true` allows `find`, `expand`, `get`, `describe`, `verify` and
  export; writes raise.

## Writing

### Add, and handle all three results

```crystal
case result = graph.add("Entity", name: "cache")
when Graphstolite::Created   then id = result.node.id
when Graphstolite::Matched   then id = result.node.id # existing node reused
when Graphstolite::Ambiguous then # pick from result.candidates, or retry with resolve: false
end
```

- Only kinds with `resolve_by` in the profile can return `Matched` or
  `Ambiguous`. A match adds the call's links to the existing node and leaves
  its name, body and props unchanged.
- `.as(Graphstolite::Created)` is safe only for kinds without `resolve_by`,
  or with `resolve: false`.

### Link in the same call

```crystal
graph.add("Memory", body: "The cache runs on SQLite",
  links: [Graphstolite::Link.new("mentions", "cache")], source: "session:42")
```

- `Link#to` is an id or a name. A name is resolved, or created if absent.
  Give `kind:` when the relation allows more than one target kind.
- `source` records provenance; use a URI such as `session:<id>`.
- Use `graph.link(src, rel, dst)` for an edge between existing nodes.

### Correct or supersede, never delete

| Situation | Call |
|---|---|
| Typo, or wording that does not change the meaning | `graph.update(id, body)` |
| A fact stopped being true, and the change matters | `graph.add(kind, body: new_text, supersedes: old_id)` |
| A node is wrong or no longer wanted | `graph.retire(id)` |

Retired nodes keep their text and leave search results. `update` also clears
a node's `stale` flag.

### Ingest reference content

```crystal
report = graph.ingest("docs/cache.md", chunks, title: "Cache design")
```

- Split the content yourself and pass the chunks in order. Split on
  structure (headings, functions, pages), not fixed sizes: re-ingest pairs
  chunks by text, so size-based windows turn one edit into many changes.
  `ingest(uri, text)` splits plain text at blank lines.
- Ingested documents and chunks are shared content: every space sees them
  and may link to them; spaces cannot change them.
- Re-ingest keeps unchanged and moved chunks' ids, keeps edited chunks' ids
  with new text, and flags nodes in any space that cite a changed or removed
  chunk as `stale`. Check `report.stale` and recheck those nodes.

## Reading

```crystal
hits = graph.find("why sqlite for the cache", kinds: ["Memory", "Fact"], k: 5, depth: 1)
hits.each { |hit| puts "##{hit.node.id} #{hit.reason}: #{hit.node.body}" }
sub = graph.expand([hits.first.node.id], rels: ["mentions"], depth: 1)
```

- `find` searches this space plus shared content. `kinds` narrows the
  similarity seeds; `depth` adds neighbours, scored lower per hop. Nodes
  without a body only connect results and are not returned.
- Each `Hit` has `score`, `hops` and a `reason` ("similar 0.73",
  "mentions #7").
- `supersedes` is followed only when named in `rels`, so old versions stay
  out of recall. Pass `include_retired: true` to see history.
- `node.stale` is true when cited content changed; treat such nodes as
  unverified.

## Errors

| Error | Cause | Response |
|---|---|---|
| `ValidationError` | Kind, relation or field not allowed by the profile | Read `hint`; it lists valid choices |
| `NodeNotFound` | Id missing, retired, or in another space | Re-find the node |
| `OwnershipError` | A space tried to change shared content, or link two content nodes | Change content only by re-ingesting |
| `SchemaError` | File from a newer version, or readonly without graph tables | Open writable once, or upgrade |

Every write checks before its first store write, so a refused call leaves
nothing behind.

## Maintenance

```crystal
graph.verify.each { |violation| puts "#{violation.rule}: #{violation.ids}" }
graph.compact if graph.maintain.compact_recommended
graph.export_markdown(STDOUT)
```

- Run `verify` in tests and after unusual failures; it should be empty.
  Pass `owns_all_entries: false` when other layers share the Vecstolite file.
- `compact` rebuilds the vector index for the whole file; run it outside
  busy periods.

## Mistakes to avoid

1. Casting every `add` result to `Created`. Resolving kinds may return
   `Matched` or `Ambiguous`.
2. Creating entities with `resolve: false` by default, which fills the graph
   with duplicates.
3. Deleting rows directly. Use `retire` or `supersedes`; `verify` reports
   what direct SQL breaks.
4. Fixed-size chunking, which makes every re-ingest look like a rewrite.
5. Expecting a space to see another space's nodes. Share through ingested
   content, or use one space.
6. Tuning `match` and `ambiguous` with the lexical embedder and keeping the
   values for a semantic one.

## Exposing a graph to a model

Graphstolite defines no tools; a harness defines them. See
`references/harness-tools.md` for a tool set, result format and model-facing
instructions to adapt.
