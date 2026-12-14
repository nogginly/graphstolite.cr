# Graphstolite Development

## Dependencies

1. Make sure you have `ops` installed, in one of the following ways:
 - as a gem via `gem install ops_team` or
 - as a tool via `brew tap nickthecook/crops && brew install ops`
2. If you are not using macOS, or a Linux that uses `apt`, please [install Crystal](https://crystal-lang.org/install/)

## Getting started

Command                        |Description                                                                       
-------------------------------|----------------------------------------------------------------------------------
`ops up`                       |Gets everything setup including `crystal` via `apt` or `brew` if applicable.      
`ops test`                     |Run the specs                                                                     
`ops lint`                     |Run `ameba` on the source and specs                                               
`ops fmt`                      |Format the source and specs                                                       
`ops docs`                     |Generate API docs in `docs/` (git-ignored)                                        
`ops build-samples`            |Build `samples/*.cr` into `bin/samples/`                                          
`ops run-samples`              |Build, then run every sample                                                      
`ops clean`                    |Remove built tools in `bin/`                                                      
`ops wipe`                     |In addition to cleaning, remove all compiler caches                               

Without `ops`, the same targets are in the `Makefile`: `make deps`, `make test`,
`make lint`, `make format`. CI uses `make`.

### Run a source file

Use `ops run samples/<SOURCEFILE>` to compile and run a specific source.

## Samples

Each sample is one file in `samples/`, named for what it shows. All use
Vecstolite's offline `LexicalEmbedder`, so none needs a model, and each writes a
temporary database that it deletes on exit.

Sample           |Shows
-----------------|---------------------------------------------------------------
`quickstart.cr`  |Open a graph, add linked nodes, find by meaning, expand links
`memory.cr`      |Resolution of duplicates, links by name, history via `supersedes`
`reference.cr`   |Ingest a document, cite a chunk, staleness on re-ingest
`spaces.cr`      |Two spaces sharing ingested content but not each other's nodes
`profile.cr`     |A custom YAML profile and the hints strict validation gives
`maintenance.cr` |`verify`, `maintain` and `export_markdown`

`ops build-samples` compiles them into `bin/samples/`, which catches API changes
that break them; `ops run-samples` also runs each, stopping at the first that
fails. Samples print what they did rather than asserting it: the specs are the
tests. The README and the skill quote them, so keep the quoted parts in step.

---

## How Graphstolite works

This section is for contributors. It describes the internal design in enough
depth to orient an experienced Crystal developer who is new to the codebase.
[DESIGN.md](./DESIGN.md) gives the full reasoning; this is the map.

### Source layout

`Graph` is one class split across files by concern, each reopening it:

File              |Holds
------------------|-------------------------------------------------------------
`graph.cr`        |Opening, spaces and profile binding, `add`, `link`, `get`, `edges`, `update`, `retire`, validation helpers
`resolver.cr`     |Matching an `add` or a named link target to an existing node; the write half of `add`
`retrieval.cr`    |`find`, `expand`, the breadth-first walk, scoring
`ingest.cr`       |Shared content: chunk pairing, staleness, the `next` chain
`maintenance.cr`  |`verify`, `maintain`, `compact`, `export_markdown`
`profile.cr`      |`Profile` and the built-in profiles in `profiles/*.yml`
`records.cr`      |`Node`, `Edge`, `Hit` and the other result records
`schema.cr`       |The `kg_*` tables and their version (`:nodoc:`)
`adapter.cr`      |The only code that calls Vecstolite (`:nodoc:`)
`error.cr`        |The error classes

### Rules every write follows

1. **Embed before the transaction.** Embedding can be slow, and the store's
   write lock is held for the whole transaction.
2. **Check before the first store write.** Inside the transaction, every
   lookup and validation runs before `Adapter#add_entry` or `delete_entry`.
   A failure after a store write makes Vecstolite rebuild its whole index on
   rollback; a failure before it costs nothing.
3. **One transaction per public call.** A node, its entry and its edges commit
   together or not at all.
4. **Never delete.** Retiring sets `valid_to` and tombstones the entry; only
   ingest retires content, and only `compact` purges tombstones.

### Ownership

A `Graph` is a handle on one space. Every query filters on the handle's space
or on shared content (`space IS NULL`), so a space never sees another's rows;
another space's node is reported as not found. Only `ingest` writes shared
content, and its one write into spaces is setting `stale` on nodes that cite a
changed or removed chunk.

### Specs

Each spec file under `spec/graphstolite/` matches a concern above, plus
`adapter_spec.cr`, which pins the Vecstolite behaviour the shard relies on.
`SpecSupport` in `spec/spec_helper.cr` provides a temporary database path, the
offline embedder, and `raw` for SQL outside the shard: specs use it to inspect
rows and, in `maintenance_spec.cr`, to break the file on purpose for `verify`.
Specs that use `raw` must touch `graph` first, so its tables exist.

## Profile schema

`schemas/profile.schema.json` is a JSON Schema (draft-07) for profile YAML
files. Editors that validate YAML do so against JSON Schema, which gives
completion, hover descriptions, and errors for misspelled fields.

Built-in profiles name the schema on their first line:

```yaml
# yaml-language-server: $schema=../../../schemas/profile.schema.json
```

- **VS Code and VSCodium** read this line through the YAML extension
  (`redhat.vscode-yaml`, also on Open VSX).
- **Other editors** using `yaml-language-server` (Neovim, Helix, Zed, Sublime
  with LSP) read it the same way.
- **Editors without that support**: map the schema to `**/profiles/*.yml` in
  the editor's JSON Schema settings.

A profile outside this repository can point at the published copy:

```yaml
# yaml-language-server: $schema=https://raw.githubusercontent.com/nogginly/graphstolite.cr/main/schemas/profile.schema.json
```

When a field is added to `Profile`, add it to the schema too;
`spec/graphstolite/profile_schema_spec.cr` fails until both agree.

## Continuous integration

`.github/workflows/ci.yml` runs on pushes and pull requests to `main`, using
the same `make` targets as local development: `deps`, then `format
ARGS=--check` and `lint` (once), `test`, and `run-samples`. It pins Crystal
versions (1.20, 1.21, 1.22.3) across Linux x86 and ARM, macOS and Windows, and
runs the latest release as an early warning that may fail. To move a pinned
version, edit the matrix.

On Windows, Crystal links SQLite through an import library the runner lacks,
so the workflow installs SQLite with Chocolatey and builds `sqlite3.lib` with
MSVC's `lib.exe` first. Building on Windows locally needs the same two steps.

## Contributions

See [README](./README.md)
