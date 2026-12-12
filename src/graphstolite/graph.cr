module Graphstolite
  # A handle on one space of a property graph stored alongside a Vecstolite
  # store, in the same file.
  #
  # A space owns its nodes and edges. Shared content (sources, documents and
  # chunks, with `space` nil) is visible from every space and may be linked
  # to, but only the content layer changes it. A space never sees another
  # space's nodes or edges.
  #
  # ```
  # Graphstolite::Graph.open("project.db", embedder) do |graph|
  #   curated = graph.space("curated")
  #   curated.add("Fact", body: "The cache is SQLite only")
  # end
  # ```
  class Graph
    DEFAULT_SPACE = "default"

    # The space this handle reads and writes.
    getter space_name : String

    # Opens or creates the store at *path*, sets up its `kg_*` tables, and
    # returns a handle on *space*. Raises `SchemaError` if the tables cannot be
    # used.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder,
                  readonly : Bool = false, space : String = DEFAULT_SPACE) : Graph
      check_space(space)
      adapter = Adapter.open(path, embedder, readonly)
      begin
        Schema.setup(adapter)
      rescue ex
        adapter.close
        raise ex
      end
      new(adapter, space)
    end

    # As `open`, closing the store when the block returns or raises.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder,
                  readonly : Bool = false, space : String = DEFAULT_SPACE, &)
      graph = open(path, embedder, readonly, space)
      begin
        yield graph
      ensure
        graph.close
      end
    end

    protected def initialize(@adapter : Adapter, @space_name : String)
    end

    # A handle on space *name* in the same store. Handles share the store, so
    # closing any of them closes it for all.
    def space(name : String) : Graph
      Graph.check_space(name)
      Graph.new(@adapter, name)
    end

    # Names of the spaces that have been written to, sorted.
    def spaces : Array(String)
      @adapter.read do |scope|
        list = [] of String
        scope.query("SELECT name FROM kg_space ORDER BY name") { |rows| rows.each { list << rows.read(String) } }
        list
      end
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

    # Creates a node in this space, with its embedding entry and its links, in
    # one transaction, and returns `Created`.
    #
    # The embedded text is *body* if present, else *name*. A node with neither
    # is refused. *source* is a URI recorded as the node's provenance; it is
    # created on first use. Links may point at nodes in this space or at shared
    # content. *supersedes* retires a node of this space and adds a
    # `supersedes` edge from the new node to it.
    #
    # Raises `NodeNotFound`, `OwnershipError` or `ArgumentError` before any
    # store write, so a refused `add` costs no index rebuild.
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
        links.each { |link| linkable(scope, link.to) }
        supersedes.try { |old| owned_entry(scope, old) }
        now = Time.utc.to_unix
        register_space(scope, now)
        source_id = source.try { |uri| ensure_source(scope, uri, now) }
        entry_id = @adapter.add_entry(text, vector)
        node_id = scope.exec(
          "INSERT INTO kg_node (space, kind, name, body, props, entry_id, source_id, valid_from) " \
          "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
          @space_name, kind, name, body, props.try(&.to_json), entry_id, source_id, now).last_insert_id
        links.each { |link| insert_edge(scope, node_id, link.rel, link.to, link.props, source_id, now) }
        supersedes.try { |old| retire_node(scope, old, node_id, now) }
      end
      Created.new(node!(node_id))
    end

    # Adds an edge in this space. Each end must be a live node of this space or
    # shared content, and at least one must belong to this space.
    def link(src : Int64, rel : String, dst : Int64, props : JSON::Any? = nil) : Edge
      check_word(rel, "relation")
      edge_id = 0_i64
      @adapter.transaction do |scope|
        src_shared = linkable(scope, src)
        dst_shared = linkable(scope, dst)
        if src_shared && dst_shared
          raise OwnershipError.new("a space cannot link two shared content nodes (##{src}, ##{dst})")
        end
        now = Time.utc.to_unix
        register_space(scope, now)
        edge_id = insert_edge(scope, src, rel, dst, props, nil, now)
      end
      @adapter.read { |scope| edge_by_id(scope, edge_id) } || raise Error.new("edge ##{edge_id} vanished after commit")
    end

    # The node with *id*, live or retired, if it belongs to this space or to
    # shared content; otherwise nil.
    def get(id : Int64) : Node?
      @adapter.read { |scope| node_by_id(scope, id) }
    end

    # Edges of this space and of shared content touching node *id*, in either
    # direction, oldest first.
    def edges(id : Int64, include_retired : Bool = false) : Array(Edge)
      @adapter.read do |scope|
        sql = "SELECT #{EDGE_COLUMNS} FROM kg_edge WHERE (src = ? OR dst = ?) AND (space = ? OR space IS NULL)"
        sql += " AND valid_to IS NULL" unless include_retired
        list = [] of Edge
        scope.query(sql + " ORDER BY id", id, id, @space_name) { |rows| rows.each { list << read_edge(rows) } }
        list
      end
    end

    # Replaces the body of a live node of this space in place: same node id,
    # new embedding entry, no history kept. Use `add(supersedes:)` when the
    # change itself matters.
    def update(id : Int64, body : String) : Node
      vector = @adapter.embed(body)
      @adapter.transaction do |scope|
        old_entry = owned_entry(scope, id)
        entry_id = @adapter.add_entry(body, vector)
        scope.exec "UPDATE kg_node SET body = ?, entry_id = ? WHERE id = ?", body, entry_id, id
        old_entry.try { |entry| @adapter.delete_entry(entry) }
      end
      node!(id)
    end

    # Ends the validity of a live node of this space and of every live edge
    # touching it. The node keeps its body, so history survives.
    # *replaced_by* adds a `supersedes` edge from that node to this one.
    def retire(id : Int64, replaced_by : Int64? = nil) : Nil
      raise ArgumentError.new("a node cannot replace itself") if id == replaced_by
      @adapter.transaction do |scope|
        owned_entry(scope, id)
        replaced_by.try { |other| owned_entry(scope, other) }
        retire_node(scope, id, replaced_by, Time.utc.to_unix)
      end
    end

    def closed? : Bool
      @adapter.closed?
    end

    # Closes the store, for this handle and every other handle on it.
    def close : Nil
      @adapter.close
    end

    protected def self.check_space(name : String) : Nil
      raise ArgumentError.new("space must not be empty") if name.strip.empty?
      raise ArgumentError.new("space must not have surrounding spaces") if name != name.strip
    end

    NODE_COLUMNS = "n.id, n.space, n.kind, n.name, n.body, n.props, s.uri, n.valid_from, n.valid_to, n.stale"
    EDGE_COLUMNS = "id, space, src, rel, dst, props, valid_from, valid_to"

    private def check_word(value : String, what : String) : Nil
      raise ArgumentError.new("#{what} must not be empty") if value.strip.empty?
    end

    private def node!(id : Int64) : Node
      get(id) || raise NodeNotFound.new(id)
    end

    private def node_by_id(scope : Vecstolite::Scope, id : Int64) : Node?
      scope.query("SELECT #{NODE_COLUMNS} FROM kg_node n LEFT JOIN kg_source s ON s.id = n.source_id " \
                  "WHERE n.id = ? AND (n.space = ? OR n.space IS NULL)", id, @space_name) do |rows|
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
        id: rows.read(Int64), space: rows.read(String?), kind: rows.read(String),
        name: rows.read(String?), body: rows.read(String?),
        props: rows.read(String?).try { |json| JSON.parse(json) }, source: rows.read(String?),
        valid_from: rows.read(Int64), valid_to: rows.read(Int64?), stale: rows.read(Int64) != 0)
    end

    private def read_edge(rows : DB::ResultSet) : Edge
      Edge.new(
        id: rows.read(Int64), space: rows.read(String?), src: rows.read(Int64), rel: rows.read(String),
        dst: rows.read(Int64), props: rows.read(String?).try { |json| JSON.parse(json) },
        valid_from: rows.read(Int64), valid_to: rows.read(Int64?))
    end

    # The space and entry id of live node *id*. Nodes of other spaces are
    # reported as not found, so a space cannot learn they exist.
    private def live_row(scope : Vecstolite::Scope, id : Int64) : {String?, Int64?}
      scope.query("SELECT space, entry_id FROM kg_node WHERE id = ? AND valid_to IS NULL " \
                  "AND (space = ? OR space IS NULL)", id, @space_name) do |rows|
        rows.each { return {rows.read(String?), rows.read(Int64?)} }
      end
      raise NodeNotFound.new(id)
    end

    # Checks that live node *id* may be linked from this space. Returns true
    # when it is shared content.
    private def linkable(scope : Vecstolite::Scope, id : Int64) : Bool
      live_row(scope, id)[0].nil?
    end

    # The entry id of live node *id*, which must belong to this space.
    private def owned_entry(scope : Vecstolite::Scope, id : Int64) : Int64?
      space, entry = live_row(scope, id)
      raise OwnershipError.new("node ##{id} is shared content and cannot be changed from a space") if space.nil?
      entry
    end

    private def register_space(scope : Vecstolite::Scope, now : Int64) : Nil
      scope.exec "INSERT OR IGNORE INTO kg_space (name, created_at) VALUES (?, ?)", @space_name, now
    end

    private def ensure_source(scope : Vecstolite::Scope, uri : String, now : Int64) : Int64
      scope.exec "INSERT OR IGNORE INTO kg_source (uri, content_hash, ingested_at) VALUES (?, '', ?)", uri, now
      scope.query_one("SELECT id FROM kg_source WHERE uri = ?", uri, as: Int64)
    end

    private def insert_edge(scope : Vecstolite::Scope, src : Int64, rel : String, dst : Int64,
                            props : JSON::Any?, source_id : Int64?, now : Int64) : Int64
      scope.exec(
        "INSERT INTO kg_edge (space, src, rel, dst, props, source_id, valid_from) VALUES (?, ?, ?, ?, ?, ?, ?)",
        @space_name, src, rel, dst, props.try(&.to_json), source_id, now).last_insert_id
    end

    # Steps:
    # 1. Retire every live edge touching the node.
    # 2. Retire the node and unlink its entry, keeping its body.
    # 3. Tombstone the entry, so it leaves search results.
    # 4. Record the replacement, if any, as a live `supersedes` edge.
    private def retire_node(scope : Vecstolite::Scope, id : Int64, replaced_by : Int64?, now : Int64) : Nil
      entry = owned_entry(scope, id)
      scope.exec "UPDATE kg_edge SET valid_to = ? WHERE (src = ? OR dst = ?) AND valid_to IS NULL", now, id, id
      scope.exec "UPDATE kg_node SET valid_to = ?, entry_id = NULL WHERE id = ?", now, id
      entry.try { |entry_id| @adapter.delete_entry(entry_id) }
      replaced_by.try { |other| insert_edge(scope, other, "supersedes", id, nil, nil, now) }
    end
  end
end
