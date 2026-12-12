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

## Contributions

See [README](./README.md)
