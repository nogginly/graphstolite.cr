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

    # The profile bound to this space.
    getter profile : Profile

    # Opens or creates the store at *path*, sets up its `kg_*` tables, and
    # returns a handle on *space* bound to *profile* (see `space`). Raises
    # `SchemaError` if the tables cannot be used.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder,
                  readonly : Bool = false, space : String = DEFAULT_SPACE,
                  profile : Profile? = nil) : Graph
      check_space(space)
      adapter = Adapter.open(path, embedder, readonly)
      begin
        Schema.setup(adapter)
        new(adapter, space, bind(adapter, space, profile))
      rescue ex
        adapter.close
        raise ex
      end
    end

    # As `open`, closing the store when the block returns or raises.
    def self.open(path : String, embedder : Vecstolite::VectorEmbedder,
                  readonly : Bool = false, space : String = DEFAULT_SPACE,
                  profile : Profile? = nil, &)
      graph = open(path, embedder, readonly, space, profile)
      begin
        yield graph
      ensure
        graph.close
      end
    end

    protected def initialize(@adapter : Adapter, @space_name : String, @profile : Profile)
    end

    # A handle on space *name* in the same store. Handles share the store, so
    # closing any of them closes it for all.
    #
    # Without *profile*, the space keeps the profile stored for it, or uses the
    # built-in "open" profile if none is stored. With *profile*, it is stored
    # for the space. Changing a stored profile may add kinds and relations, but
    # may not remove one still in use; a readonly store cannot change it.
    def space(name : String, profile : Profile? = nil) : Graph
      Graph.check_space(name)
      Graph.new(@adapter, name, Graph.bind(@adapter, name, profile))
    end

    # Summarises this space for a model: profile, counts, and guidance.
    def describe : Description
      @adapter.read do |scope|
        kinds = @profile.kinds.keys.to_h { |kind| {kind, 0_i64} }
        scope.query("SELECT kind, COUNT(*) FROM kg_node WHERE space = ? AND valid_to IS NULL GROUP BY kind",
          @space_name) { |rows| rows.each { kinds[rows.read(String)] = rows.read(Int64) } }
        relations = @profile.relations.keys.to_h { |rel| {rel, 0_i64} }
        scope.query("SELECT rel, COUNT(*) FROM kg_edge WHERE space = ? AND valid_to IS NULL GROUP BY rel",
          @space_name) { |rows| rows.each { relations[rows.read(String)] = rows.read(Int64) } }
        Description.new(@space_name, @profile.name, @profile.strict?, kinds, relations, @profile.guidance)
      end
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

    # Adds a node to this space, or reuses an existing one, with its links, in
    # one transaction.
    #
    # When the kind has `resolve_by` in the profile, `add` first looks for a
    # live node of the same kind in this space: by exact name or alias,
    # ignoring case, then by embedding similarity. A match at or above the
    # kind's `match` threshold returns `Matched`, and the links are added to
    # that node (existing identical edges are not repeated); its name, body and
    # props are left as they are. Candidates between `ambiguous` and `match`
    # return `Ambiguous` and write nothing. Otherwise the node is created and
    # `Created` is returned. *resolve* false, or *supersedes*, always creates.
    #
    # The profile decides what text is embedded (`embed`), and in a strict
    # profile which kinds and relations are allowed. A node with neither name
    # nor body is refused. *aliases* are extra names that exact resolution
    # matches. *source* is a URI recorded as the node's provenance; it is
    # created on first use. Links may point at nodes in this space, at shared
    # content, or at a name (see `Link`). *supersedes* retires a node of this
    # space and adds a `supersedes` edge from the new node to it.
    #
    # Raises `ValidationError`, `NodeNotFound`, `OwnershipError` or
    # `ArgumentError` before any store write, so a refused `add` costs no
    # index rebuild.
    def add(kind : String, name : String? = nil, body : String? = nil,
            props : JSON::Any? = nil, links : Array(Link) = [] of Link,
            source : String? = nil, supersedes : Int64? = nil,
            aliases : Array(String) = [] of String, resolve : Bool = true) : AddResult
      check_word(kind, "kind")
      links.each { |link| check_word(link.rel, "relation") }
      raise ArgumentError.new("a node needs a name or a body") if name.nil? && body.nil?
      precheck_names(kind, links.map(&.rel))
      text = embed_text(kind, name, body)
      vector = text.try { |content| @adapter.embed(content) }
      targets = plan_targets(kind, links)

      matched = nil.as(Matched?)
      if resolve && supersedes.nil?
        case found = resolve_node(kind, name, vector)
        when Ambiguous then return found
        when Matched   then matched = found
        end
      end

      draft = Draft.new(kind, name, body, props, text, vector, source, supersedes, aliases)
      node_id = 0_i64
      @adapter.transaction { |scope| node_id = write_add(scope, draft, links, targets, matched) }
      matched ? Matched.new(node!(node_id), matched.score) : Created.new(node!(node_id))
    end

    # Adds *name* as an alias of a live node of this space, for exact
    # resolution.
    def alias(id : Int64, name : String) : Nil
      check_word(name, "alias")
      @adapter.transaction do |scope|
        owned_entry(scope, id)
        add_alias(scope, id, name)
      end
    end

    # Adds an edge in this space. Each end must be a live node of this space or
    # shared content, and at least one must belong to this space.
    def link(src : Int64, rel : String, dst : Int64, props : JSON::Any? = nil) : Edge
      check_word(rel, "relation")
      precheck_names(nil, [rel])
      edge_id = 0_i64
      @adapter.transaction do |scope|
        src_shared, src_kind = linkable(scope, src)
        dst_shared, dst_kind = linkable(scope, dst)
        if src_shared && dst_shared
          raise OwnershipError.new("a space cannot link two shared content nodes (##{src}, ##{dst})")
        end
        now = Time.utc.to_unix
        register_space(scope, now)
        check_relation(scope, rel, src_kind, dst_kind, now)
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
    #
    # When the kind embeds only its name, or nothing, the entry is kept.
    # Updating clears the node's stale flag.
    def update(id : Int64, body : String) : Node
      node = node!(id)
      text = embed_text(node.kind, node.name, body)
      reembed = text && text != embed_text(node.kind, node.name, node.body)
      vector = reembed && text ? @adapter.embed(text) : nil
      @adapter.transaction do |scope|
        old_entry = owned_entry(scope, id)
        if (content = text) && (embedding = vector)
          entry_id = @adapter.add_entry(content, embedding)
          scope.exec "UPDATE kg_node SET body = ?, entry_id = ?, stale = 0 WHERE id = ?", body, entry_id, id
          old_entry.try { |entry| @adapter.delete_entry(entry) }
        else
          scope.exec "UPDATE kg_node SET body = ?, stale = 0 WHERE id = ?", body, id
        end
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

    private NODE_COLUMNS = "n.id, n.space, n.kind, n.name, n.body, n.props, s.uri, n.valid_from, n.valid_to, n.stale"
    private EDGE_COLUMNS = "id, space, src, rel, dst, props, valid_from, valid_to"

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

    # The space, entry id and kind of live node *id*. Nodes of other spaces
    # are reported as not found, so a space cannot learn they exist.
    private def live_row(scope : Vecstolite::Scope, id : Int64) : {String?, Int64?, String}
      scope.query("SELECT space, entry_id, kind FROM kg_node WHERE id = ? AND valid_to IS NULL " \
                  "AND (space = ? OR space IS NULL)", id, @space_name) do |rows|
        rows.each { return {rows.read(String?), rows.read(Int64?), rows.read(String)} }
      end
      raise NodeNotFound.new(id)
    end

    # Checks that live node *id* may be linked from this space. Returns
    # whether it is shared content, and its kind.
    private def linkable(scope : Vecstolite::Scope, id : Int64) : {Bool, String}
      space, _, kind = live_row(scope, id)
      {space.nil?, kind}
    end

    # The entry id of live node *id*, which must belong to this space.
    private def owned_entry(scope : Vecstolite::Scope, id : Int64) : Int64?
      space, entry, _ = live_row(scope, id)
      raise OwnershipError.new("node ##{id} is shared content and cannot be changed from a space") if space.nil?
      entry
    end

    # The text to embed for a node of *kind*, or nil for none, per the
    # profile. Undeclared kinds embed the body, else the name.
    private def embed_text(kind : String, name : String?, body : String?) : String?
      case @profile.kinds[kind]?.try(&.embed)
      when nil
        body || name
      when Profile::Embed::None
        nil
      when Profile::Embed::Name
        name || raise ValidationError.new("kind '#{kind}' is found by its name.", "give a name.")
      when Profile::Embed::Body
        body || raise ValidationError.new("kind '#{kind}' is found by its body.", "give a body.")
      else
        [name, body].compact.join("\n")
      end
    end

    # Refuses undeclared names under a strict profile before any embedding.
    private def precheck_names(kind : String?, rels : Array(String)) : Nil
      return unless @profile.strict?
      if kind && !@profile.kinds.has_key?(kind)
        raise ValidationError.new("unknown kind '#{kind}'.", "valid kinds: #{@profile.kinds.keys.join(", ")}.")
      end
      rels.each do |rel|
        next if @profile.relations.has_key?(rel)
        raise ValidationError.new("unknown relation '#{rel}'.", "valid relations: #{@profile.relations.keys.join(", ")}.")
      end
    end

    private def check_kind(scope : Vecstolite::Scope, kind : String, now : Int64) : Nil
      return if @profile.kinds.has_key?(kind)
      note_vocab(scope, "kind", kind, now)
    end

    # Under a strict profile, *rel* must allow *from_kind* to *to_kind*. Under
    # an open profile, an undeclared relation is recorded.
    private def check_relation(scope : Vecstolite::Scope, rel : String, from_kind : String,
                               to_kind : String, now : Int64) : Nil
      spec = @profile.relations[rel]?
      return note_vocab(scope, "relation", rel, now) unless spec
      return unless @profile.strict?
      allowed = spec.from.try(&.includes?(from_kind)) != false && spec.to.try(&.includes?(to_kind)) != false
      return if allowed
      raise ValidationError.new("relation '#{rel}' is not allowed from #{from_kind} to #{to_kind}.",
        valid_between(from_kind, to_kind))
    end

    private def valid_between(from_kind : String, to_kind : String) : String
      names = @profile.relations.select do |_, spec|
        spec.from.try(&.includes?(from_kind)) != false && spec.to.try(&.includes?(to_kind)) != false
      end.keys
      return "no relation is allowed from #{from_kind} to #{to_kind}." if names.empty?
      "valid from #{from_kind} to #{to_kind}: #{names.join(", ")}."
    end

    private def note_vocab(scope : Vecstolite::Scope, type : String, name : String, now : Int64) : Nil
      scope.exec "INSERT INTO kg_vocab (space, type, name, first_seen, uses) VALUES (?, ?, ?, ?, 1) " \
                 "ON CONFLICT(space, type, name) DO UPDATE SET uses = uses + 1", @space_name, type, name, now
    end

    # The profile for *space*: *profile* if given (stored after checking the
    # change), else the stored one, else the built-in "open" profile.
    protected def self.bind(adapter : Adapter, space : String, profile : Profile?) : Profile
      stored = adapter.read do |scope|
        scope.query_one?("SELECT profile FROM kg_space WHERE name = ?", space, as: String?)
      end.try { |json| Profile.from_json(json) }
      return stored || Profile.builtin("open") unless profile
      return profile if stored == profile
      raise ValidationError.new("space '#{space}' has a different profile and the store is readonly.", "") if adapter.readonly?

      adapter.transaction do |scope|
        stored.try { |old| check_profile_change(scope, space, old, profile) }
        scope.exec "INSERT INTO kg_space (name, profile, created_at) VALUES (?, ?, ?) " \
                   "ON CONFLICT(name) DO UPDATE SET profile = excluded.profile",
          space, profile.to_json, Time.utc.to_unix
      end
      profile
    end

    # Refuses removing a kind or relation that live rows of *space* still use.
    protected def self.check_profile_change(scope : Vecstolite::Scope, space : String, old : Profile, new : Profile) : Nil
      (old.kinds.keys - new.kinds.keys).each do |kind|
        used = scope.scalar("SELECT COUNT(*) FROM kg_node WHERE space = ? AND kind = ? AND valid_to IS NULL", space, kind).as(Int64)
        next if used == 0
        raise ValidationError.new("cannot remove kind '#{kind}': #{used} live nodes in '#{space}' use it.",
          "retire them first, or keep the kind.")
      end
      (old.relations.keys - new.relations.keys).each do |rel|
        used = scope.scalar("SELECT COUNT(*) FROM kg_edge WHERE space = ? AND rel = ? AND valid_to IS NULL", space, rel).as(Int64)
        next if used == 0
        raise ValidationError.new("cannot remove relation '#{rel}': #{used} live edges in '#{space}' use it.",
          "retire them first, or keep the relation.")
      end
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
