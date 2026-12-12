module Graphstolite
  # A property graph stored alongside a Vecstolite store, in the same file.
  #
  # ```
  # Graphstolite::Graph.open("project.db", embedder) do |graph|
  #   graph.schema_version # => 1
  # end
  # ```
  class Graph
    # Opens or creates the store at *path* and sets up its `kg_*` tables.
    # Raises `SchemaError` if the tables cannot be used.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder, readonly : Bool = false) : Graph
      adapter = Adapter.open(path, embedder, readonly)
      begin
        Schema.setup(adapter)
      rescue ex
        adapter.close
        raise ex
      end
      new(adapter)
    end

    # As `open`, closing the graph when the block returns or raises.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder, readonly : Bool = false, &)
      graph = open(path, embedder, readonly)
      begin
        yield graph
      ensure
        graph.close
      end
    end

    protected def initialize(@adapter : Adapter)
    end

    def path : String
      @adapter.path
    end

    def readonly? : Bool
      @adapter.readonly?
    end

    # The version of the file's `kg_*` tables.
    def schema_version : Int32
      @adapter.read { |scope| Schema.stored_version(scope) } || 0
    end

    def closed? : Bool
      @adapter.closed?
    end

    def close : Nil
      @adapter.close
    end
  end
end
