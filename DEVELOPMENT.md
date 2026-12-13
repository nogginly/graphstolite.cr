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
`ops clean`                    |Remove built tools in `bin/`                                                      
`ops wipe`                     |In addition to cleaning, remove all compiler caches                               

Without `ops`, the same targets are in the `Makefile`: `make deps`, `make test`,
`make lint`, `make format`. CI uses `make`.

### Run a source file

Use `ops run samples/<SOURCEFILE>` to compile and run a specific source.

## Samples

Each sample is named for what it shows, and runs with `LexicalEmbedder` by default, so
none needs a model download. Some may support an option to use a different embedder.

> TODO

---

## How Graphstolite works

This section is for contributors. It describes the internal design in enough
depth to orient an experienced Crystal developer who is new to the codebase.

> TODO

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

## Contributions

See [README](./README.md)
