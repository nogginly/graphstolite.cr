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
  record Link, rel : String, to : Int64, props : JSON::Any? = nil

  # `Graph#add` created a new node.
  record Created, node : Node

  # `Graph#add` reused an existing node instead of creating a duplicate.
  record Matched, node : Node, score : Float64

  # `Graph#add` found several plausible existing nodes and created nothing.
  record Ambiguous, candidates : Array(Node)

  # The outcome of `Graph#add`. Until resolution is implemented, always `Created`.
  alias AddResult = Created | Matched | Ambiguous
end
