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

    # Creates a node, its embedding entry and its links in one transaction,
    # and returns `Created`.
    #
    # The embedded text is *body* if present, else *name*. A node with neither
    # is refused. *source* is a URI recorded as the node's provenance; it is
    # created on first use. *supersedes* retires that node and adds a
    # `supersedes` edge from the new node to it.
    #
    # Raises `NodeNotFound` if a link target or *supersedes* is not live, and
    # `ArgumentError` for an empty kind or relation. Both are checked before
    # any store write, so a refused `add` costs no index rebuild.
    def add(kind : String, name : String? = nil, body : String? = nil,
            props : JSON::Any? = nil, links : Array(Link) = [] of Link,
            source : String? = nil, supersedes : Int64? = nil) : AddResult
      check_word(kind, "kind")
      links.each { |link| check_word(link.rel, "relation") }
      text = body || name
      raise ArgumentError.new("a node needs a name or a body") unless text
      vector = @adapter.embed(text)

      node_id = 0_i64
      @adapter.transaction do |scope|
        links.each { |link| require_live(scope, link.to) }
        supersedes.try { |old| require_live(scope, old) }
        now = Time.utc.to_unix
        source_id = source.try { |uri| ensure_source(scope, uri, now) }
        entry_id = @adapter.add_entry(text, vector)
        node_id = scope.exec(
          "INSERT INTO kg_node (kind, name, body, props, entry_id, source_id, valid_from) " \
          "VALUES (?, ?, ?, ?, ?, ?, ?)",
          kind, name, body, props.try(&.to_json), entry_id, source_id, now).last_insert_id
        links.each { |link| insert_edge(scope, node_id, link.rel, link.to, link.props, source_id, now) }
        supersedes.try { |old| retire_node(scope, old, node_id, now) }
      end
      Created.new(node!(node_id))
    end

    # Adds an edge between two live nodes.
    def link(src : Int64, rel : String, dst : Int64, props : JSON::Any? = nil) : Edge
      check_word(rel, "relation")
      edge_id = 0_i64
      @adapter.transaction do |scope|
        require_live(scope, src)
        require_live(scope, dst)
        edge_id = insert_edge(scope, src, rel, dst, props, nil, Time.utc.to_unix)
      end
      @adapter.read { |scope| edge_by_id(scope, edge_id) } || raise Error.new("edge ##{edge_id} vanished after commit")
    end

    # The node with *id*, live or retired, or nil if it never existed.
    def get(id : Int64) : Node?
      @adapter.read { |scope| node_by_id(scope, id) }
    end

    # Edges touching node *id*, in either direction, oldest first.
    def edges(id : Int64, include_retired : Bool = false) : Array(Edge)
      @adapter.read do |scope|
        sql = "SELECT #{EDGE_COLUMNS} FROM kg_edge WHERE (src = ? OR dst = ?)"
        sql += " AND valid_to IS NULL" unless include_retired
        list = [] of Edge
        scope.query(sql + " ORDER BY id", id, id) { |rows| rows.each { list << read_edge(rows) } }
        list
      end
    end

    # Replaces a live node's body in place: same node id, new embedding entry,
    # no history kept. Use `add(supersedes:)` when the change itself matters.
    def update(id : Int64, body : String) : Node
      vector = @adapter.embed(body)
      @adapter.transaction do |scope|
        old_entry = live_entry(scope, id)
        entry_id = @adapter.add_entry(body, vector)
        scope.exec "UPDATE kg_node SET body = ?, entry_id = ? WHERE id = ?", body, entry_id, id
        old_entry.try { |entry| @adapter.delete_entry(entry) }
      end
      node!(id)
    end

    # Ends a live node's validity and that of every live edge touching it.
    # The node keeps its body, so history survives. *replaced_by* adds a
    # `supersedes` edge from that node to this one.
    def retire(id : Int64, replaced_by : Int64? = nil) : Nil
      raise ArgumentError.new("a node cannot replace itself") if id == replaced_by
      @adapter.transaction do |scope|
        require_live(scope, id)
        replaced_by.try { |other| require_live(scope, other) }
        retire_node(scope, id, replaced_by, Time.utc.to_unix)
      end
    end

    def closed? : Bool
      @adapter.closed?
    end

    def close : Nil
      @adapter.close
    end

    NODE_COLUMNS = "n.id, n.kind, n.name, n.body, n.props, s.uri, n.valid_from, n.valid_to, n.stale"
    EDGE_COLUMNS = "id, src, rel, dst, props, valid_from, valid_to"

    private def check_word(value : String, what : String) : Nil
      raise ArgumentError.new("#{what} must not be empty") if value.strip.empty?
    end

    private def node!(id : Int64) : Node
      get(id) || raise NodeNotFound.new(id)
    end

    private def node_by_id(scope : Vecstolite::Scope, id : Int64) : Node?
      scope.query("SELECT #{NODE_COLUMNS} FROM kg_node n LEFT JOIN kg_source s ON s.id = n.source_id " \
                  "WHERE n.id = ?", id) do |rows|
        rows.each { return read_node(rows) }
      end
      nil
    end

    private def edge_by_id(scope : Vecstolite::Scope, id : Int64) : Edge?
      scope.query("SELECT #{EDGE_COLUMNS} FROM kg_edge WHERE id = ?", id) do |rows|
        rows.each { return read_edge(rows) }
      end
      nil
    end

    private def read_node(rows : DB::ResultSet) : Node
      Node.new(
        id: rows.read(Int64), kind: rows.read(String), name: rows.read(String?), body: rows.read(String?),
        props: rows.read(String?).try { |json| JSON.parse(json) }, source: rows.read(String?),
        valid_from: rows.read(Int64), valid_to: rows.read(Int64?), stale: rows.read(Int64) != 0)
    end

    private def read_edge(rows : DB::ResultSet) : Edge
      Edge.new(
        id: rows.read(Int64), src: rows.read(Int64), rel: rows.read(String), dst: rows.read(Int64),
        props: rows.read(String?).try { |json| JSON.parse(json) },
        valid_from: rows.read(Int64), valid_to: rows.read(Int64?))
    end

    private def require_live(scope : Vecstolite::Scope, id : Int64) : Nil
      live_entry(scope, id)
    end

    # The entry id of live node *id* (nil if it has none); raises if not live.
    private def live_entry(scope : Vecstolite::Scope, id : Int64) : Int64?
      scope.query("SELECT entry_id FROM kg_node WHERE id = ? AND valid_to IS NULL", id) do |rows|
        rows.each { return rows.read(Int64?) }
      end
      raise NodeNotFound.new(id)
    end

    private def ensure_source(scope : Vecstolite::Scope, uri : String, now : Int64) : Int64
      scope.exec "INSERT OR IGNORE INTO kg_source (uri, content_hash, ingested_at) VALUES (?, '', ?)", uri, now
      scope.query_one("SELECT id FROM kg_source WHERE uri = ?", uri, as: Int64)
    end

    private def insert_edge(scope : Vecstolite::Scope, src : Int64, rel : String, dst : Int64,
                            props : JSON::Any?, source_id : Int64?, now : Int64) : Int64
      scope.exec(
        "INSERT INTO kg_edge (src, rel, dst, props, source_id, valid_from) VALUES (?, ?, ?, ?, ?, ?)",
        src, rel, dst, props.try(&.to_json), source_id, now).last_insert_id
    end

    # Steps:
    # 1. Retire every live edge touching the node.
    # 2. Retire the node and unlink its entry, keeping its body.
    # 3. Tombstone the entry, so it leaves search results.
    # 4. Record the replacement, if any, as a live `supersedes` edge.
    private def retire_node(scope : Vecstolite::Scope, id : Int64, replaced_by : Int64?, now : Int64) : Nil
      entry = live_entry(scope, id)
      scope.exec "UPDATE kg_edge SET valid_to = ? WHERE (src = ? OR dst = ?) AND valid_to IS NULL", now, id, id
      scope.exec "UPDATE kg_node SET valid_to = ?, entry_id = NULL WHERE id = ?", now, id
      entry.try { |entry_id| @adapter.delete_entry(entry_id) }
      replaced_by.try { |other| insert_edge(scope, other, "supersedes", id, nil, nil, now) }
    end
  end
end
