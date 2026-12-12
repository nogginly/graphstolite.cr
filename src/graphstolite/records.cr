module Graphstolite
  # A node as stored. `valid_to` is nil while the node is live; `source` is the
  # URI of the source that produced it. `space` is nil for shared content.
  record Node, id : Int64, space : String?, kind : String, name : String?, body : String?,
    props : JSON::Any?, source : String?, valid_from : Int64, valid_to : Int64?, stale : Bool do
    def live? : Bool
      valid_to.nil?
    end

    def content? : Bool
      space.nil?
    end
  end

  # A directed, typed relation between two nodes. `valid_to` is nil while live.
  # `space` is nil for edges inside shared content.
  record Edge, id : Int64, space : String?, src : Int64, rel : String, dst : Int64,
    props : JSON::Any?, valid_from : Int64, valid_to : Int64? do
    def live? : Bool
      valid_to.nil?
    end
  end

  # An edge to create together with a node, from that node to `to`.
  #
  # `to` is a node id, or a name. A name is resolved like `Graph#add` resolves
  # a node of `kind`, and the node is created if none matches. `kind` may be
  # omitted when the profile's relation allows exactly one target kind.
  record Link, rel : String, to : Int64 | String, props : JSON::Any? = nil, kind : String? = nil

  # A retrieval result. `hops` is 0 for a node found by similarity, and the
  # walk distance for one reached by expansion. `reason` says why it was
  # returned, in a form a model can read.
  record Hit, node : Node, score : Float64, hops : Int32, reason : String

  # The neighbourhood returned by `Graph#expand`. `truncated` is true when a
  # limit cut the walk short.
  record Subgraph, nodes : Array(Node), edges : Array(Edge), truncated : Bool

  # A summary of one space for a model: its profile, what it holds, and how
  # to use it. Counts are of live nodes and edges; kinds and relations in use
  # but not declared are included with their counts.
  record Description, space : String, profile : String, strict : Bool,
    kinds : Hash(String, Int64), relations : Hash(String, Int64), guidance : String

  # What `Graph#ingest` did to a source. `unchanged` is true when the content
  # matched the stored hash and nothing was written. `stale` counts nodes in
  # any space newly flagged because a chunk they link to changed or went away.
  record IngestReport, uri : String, document : Int64?, unchanged : Bool,
    kept : Int32, changed : Int32, added : Int32, removed : Int32, stale : Int32

  # A broken integrity rule found by `Graph#verify`. `rule` names the rule;
  # `ids` are the rows involved (nodes, edges or entries, as `detail` says).
  record Violation, rule : String, detail : String, ids : Array(Int64)

  # The state of the vector store's tombstones, from `Graph#maintain`.
  record MaintenanceAdvice, live_entries : Int32, tombstones : Int32,
    compact_recommended : Bool, reason : String

  # `Graph#add` created a new node.
  record Created, node : Node

  # `Graph#add` reused an existing node instead of creating a duplicate.
  record Matched, node : Node, score : Float64

  # `Graph#add` found several plausible existing nodes and created nothing.
  record Ambiguous, candidates : Array(Node)

  # The outcome of `Graph#add`.
  alias AddResult = Created | Matched | Ambiguous
end
