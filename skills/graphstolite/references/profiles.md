# Writing profiles

A profile is YAML, validated by `schemas/profile.schema.json`. Start a file
with this line for editor completion:

```yaml
# yaml-language-server: $schema=https://raw.githubusercontent.com/nogginly/graphstolite.cr/main/schemas/profile.schema.json
```

Load it with `Graphstolite::Profile.load(path)` or `Profile.from_yaml(text)`.

## Fields

| Field | Default | Meaning |
|---|---|---|
| `name` | required | Shown by `describe` |
| `version` | 1 | Version of the profile's content |
| `strict` | true | Refuse undeclared kinds and relations; false records them in `kg_vocab` |
| `kinds.<Kind>.embed` | `body` | `none`, `name`, `body` or `name_body`: the text made searchable |
| `kinds.<Kind>.resolve_by` | `[]` | `name`, `alias`: how `add` recognises an existing node |
| `kinds.<Kind>.match` | 0.85 | Similarity at or above which `add` reuses a node |
| `kinds.<Kind>.ambiguous` | 0.70 | Similarity at or above which `add` reports candidates |
| `relations.<rel>.from`, `.to` | any | Allowed source and target kinds |
| `relations.<rel>.traverse` | true | Whether `find` and `expand` follow it unless named |
| `scoring.hop_decay` | 0.5 | Score multiplier per hop from a similarity match |
| `guidance` | "" | Instructions for a model, returned by `describe` |

## Choosing kinds

1. **Things referred to by name** (people, components, libraries,
   ingredients): `embed: name`, `resolve_by: [name, alias]`. These are the
   hubs other nodes link to, and resolution keeps them unique.
2. **Statements** (memories, facts, claims, decisions): `embed: body`, no
   `resolve_by`. Each statement is its own node; link it to the things it is
   about.
3. **Containers without searchable text**: `embed: none`.
4. **Shared content**: declare `Document` and `Chunk` if this space's nodes
   should cite ingested content, with a relation such as
   `cites: { from: [Memory, Fact], to: [Chunk, Document] }`.

Keep kinds few (four to eight). A small model chooses well among a few
named kinds and poorly among many.

## Choosing relations

1. Name relations as verbs read from source to target: `mentions`, `cites`,
   `depends_on`, `supersedes`.
2. Restrict `from` and `to`. Tight endpoints make strict errors precise:
   "valid from Fact to Entity: mentions."
3. Declare `supersedes: { traverse: false }` for kinds that change over time,
   so history stays out of recall.
4. Set `traverse: false` on relations that would flood expansion, such as
   links from every note to a project-wide entity.

## Thresholds

`match` and `ambiguous` are cosine similarities, so their meaning depends on
the embedder. Set them by measuring: embed pairs you consider the same thing
and pairs you consider different, and place `match` above the different pairs
and `ambiguous` below the same ones. Values tuned with `LexicalEmbedder` do not
carry over to a semantic embedder.

## Changing a profile

Binding a changed profile to a space may add kinds and relations and may flip
`strict`. Removing a kind or relation that live nodes or edges still use is
refused; retire them first. A readonly store cannot change a profile.

## Open profiles

`strict: false` accepts any names and counts each new one in `kg_vocab` per
space. Use it for exploration, then review the recorded names and promote the
useful ones into a strict profile.
