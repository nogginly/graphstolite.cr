module Graphstolite
  # The only code that calls Vecstolite. Everything else in Graphstolite goes
  # through this class, so a change in Vecstolite's API changes this file alone.
  #
  # Requires Vecstolite `~> 0.8.0` for caller scopes and restricted search.
  class Adapter
    alias Store = Vecstolite::Store(JSON::Any, JSON::Any)

    getter? readonly : Bool

    # Opens or creates the Vecstolite store at *path*.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder, readonly : Bool = false) : Adapter
      new(Store.open(path, embedder, readonly: readonly), readonly)
    end

    def initialize(@store : Store, @readonly : Bool)
    end

    # Runs the block in one write transaction. Store writes inside it join the
    # same transaction. Raises on a readonly or closed store.
    def transaction(& : Vecstolite::Scope ->) : Nil
      @store.transaction { |scope| yield scope }
    end

    # Runs the block in one read transaction and returns its value. Writes
    # inside it raise. Allowed on a readonly store.
    def read(& : Vecstolite::Scope -> T) : T forall T
      @store.read { |scope| yield scope }
    end

    def embedder : Vecstolite::VectorEmbedder
      @store.embedder
    end

    def path : String
      @store.path
    end

    def closed? : Bool
      @store.closed?
    end

    def close : Nil
      @store.close unless @store.closed?
    end
  end
end
