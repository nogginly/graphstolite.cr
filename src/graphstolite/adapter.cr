module Graphstolite
  # :nodoc:
  #
  # The only code that calls Vecstolite. Everything else in Graphstolite goes
  # through this class, so a change in Vecstolite's API changes this file alone.
  #
  # Requires Vecstolite `~> 0.8.1`: 0.8.0 for caller scopes and restricted
  # search, 0.8.1 for database paths that open correctly on Windows.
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

    # Embeds *text*. Call outside `transaction`, so the embedder never runs
    # while the write lock is held.
    def embed(text : String) : Vecstolite::Embedding
      @store.embedder.embed(text)
    end

    # Embeds several texts, in one request where the embedder supports it.
    def embed_all(texts : Array(String)) : Array(Vecstolite::Embedding)
      texts.empty? ? [] of Vecstolite::Embedding : @store.embedder.embed_all(texts)
    end

    # Adds an entry with a precomputed vector and returns its id. Joins an
    # open `transaction`.
    def add_entry(text : String, vector : Vecstolite::Embedding) : Int64
      @store.add(text, vector: vector)
    end

    # The *k* entries nearest *vector* among *allowed*, as entry id and cosine
    # similarity, best first.
    def search(vector : Vecstolite::Embedding, k : Int32, allowed : Set(Int64)) : Array({Int64, Float64})
      @store.search_vector(vector, k: k, allowed: allowed).map { |hit| {hit.id, hit.score.to_f64} }
    end

    # Whether a restricted search over *size* entries takes the exact branch.
    def exact_search?(size : Int32) : Bool
      @store.exact_search?(size)
    end

    # Tombstones an entry. Joins an open `transaction`.
    def delete_entry(id : Int64) : Bool
      @store.delete(id)
    end

    # Live entries in the store.
    def live_entries : Int32
      @store.size
    end

    # Deleted entries awaiting compaction.
    def tombstones : Int32
      @store.tombstones
    end

    # Purges tombstoned entries and rebuilds the index. Slow on large stores;
    # raises inside `transaction` or `read`.
    def compact : Nil
      @store.compact!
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
