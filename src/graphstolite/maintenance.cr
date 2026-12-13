module Graphstolite
  class Graph
    # Tombstones at or above this share of all entries make `maintain`
    # recommend compaction.
    private COMPACT_RATIO = 0.25

    # Fewer tombstones than this never make compaction worth its rebuild.
    private COMPACT_MIN = 100

    # Checks the whole file's graph against its integrity rules and returns
    # every violation; an empty array means the file is consistent.
    #
    # Rules:
    # - `dangling_edge`: an edge names a node that does not exist.
    # - `dead_entry`: a live node points at a missing or deleted entry.
    # - `retired_entry`: a retired node still points at an entry.
    # - `missing_entry`: a live node of a kind its profile embeds (or a chunk)
    #   has no entry.
    # - `orphan_entry`: a live entry belongs to no live node. Skipped when
    #   *owns_all_entries* is false, for files shared with other layers.
    # - `edge_to_retired`: a live edge touches a retired node; `supersedes`
    #   edges are exempt.
    # - `cross_space_edge`: an edge connects a node outside its own space and
    #   shared content.
    # - `undeclared`: a live node kind or edge relation is missing from its
    #   space's strict profile.
    def verify(owns_all_entries : Bool = true) : Array(Violation)
      @adapter.read do |scope|
        found = [] of Violation
        check(scope, found, "dangling_edge", "edges naming missing nodes", <<-SQL)
          SELECT e.id FROM kg_edge e
          LEFT JOIN kg_node s ON s.id = e.src LEFT JOIN kg_node d ON d.id = e.dst
          WHERE s.id IS NULL OR d.id IS NULL
          SQL
        check(scope, found, "dead_entry", "live nodes whose entry is missing or deleted", <<-SQL)
          SELECT n.id FROM kg_node n LEFT JOIN vecsto_entries v ON v.id = n.entry_id
          WHERE n.valid_to IS NULL AND n.entry_id IS NOT NULL AND (v.id IS NULL OR v.deleted = 1)
          SQL
        check(scope, found, "retired_entry", "retired nodes still pointing at an entry", <<-SQL)
          SELECT id FROM kg_node WHERE valid_to IS NOT NULL AND entry_id IS NOT NULL
          SQL
        if owns_all_entries
          check(scope, found, "orphan_entry", "live entries that no live node owns", <<-SQL)
            SELECT v.id FROM vecsto_entries v WHERE v.deleted = 0 AND NOT EXISTS
              (SELECT 1 FROM kg_node n WHERE n.entry_id = v.id AND n.valid_to IS NULL)
            SQL
        end
        check(scope, found, "edge_to_retired", "live edges touching a retired node", <<-SQL)
          SELECT e.id FROM kg_edge e JOIN kg_node s ON s.id = e.src JOIN kg_node d ON d.id = e.dst
          WHERE e.valid_to IS NULL AND e.rel <> 'supersedes'
            AND (s.valid_to IS NOT NULL OR d.valid_to IS NOT NULL)
          SQL
        check(scope, found, "cross_space_edge", "edges reaching outside their space and shared content", <<-SQL)
          SELECT e.id FROM kg_edge e JOIN kg_node s ON s.id = e.src JOIN kg_node d ON d.id = e.dst
          WHERE (e.space IS NULL AND (s.space IS NOT NULL OR d.space IS NOT NULL))
             OR (e.space IS NOT NULL AND ((s.space IS NOT NULL AND s.space <> e.space)
                                       OR (d.space IS NOT NULL AND d.space <> e.space)))
          SQL
        check_profiles(scope, found)
        found
      end
    end

    # Reports tombstones left by retiring, updating and re-ingesting, and
    # whether compaction is worth its cost. Never compacts.
    def maintain : MaintenanceAdvice
      live = @adapter.live_entries
      dead = @adapter.tombstones
      total = live + dead
      ratio = total == 0 ? 0.0 : dead / total
      recommended = dead >= COMPACT_MIN && ratio >= COMPACT_RATIO
      reason =
        if recommended
          "#{dead} of #{total} entries (#{(ratio * 100).round.to_i}%) are tombstones; compaction rebuilds the index"
        elsif dead < COMPACT_MIN
          "#{dead} tombstones, fewer than #{COMPACT_MIN}"
        else
          "#{(ratio * 100).round.to_i}% tombstones, below #{(COMPACT_RATIO * 100).to_i}%"
        end
      MaintenanceAdvice.new(live, dead, recommended, reason)
    end

    # Purges tombstoned entries and rebuilds the vector index, for every space
    # in the file. Slow on large stores; call it when `maintain` recommends it.
    def compact : Nil
      @adapter.compact
    end

    # Writes this space as Markdown, grouped by kind, for a person to read:
    # each node with its id, flags, source, body, and outgoing edges.
    def export_markdown(io : IO, include_retired : Bool = false) : Nil
      @adapter.read do |scope|
        io << "# " << @space_name << "\n\n"
        io << "Profile: " << @profile.name << (@profile.strict? ? " (strict)" : " (open)") << "\n"
        nodes = space_nodes(scope, include_retired)
        nodes.group_by(&.kind).to_a.sort_by!(&.[0]).each do |kind, group|
          io << "\n## " << kind << "\n"
          group.each { |node| export_node(scope, io, node, include_retired) }
        end
      end
    end

    private def check(scope : Vecstolite::Scope, found : Array(Violation), rule : String,
                      detail : String, sql : String) : Nil
      ids = [] of Int64
      scope.query(sql) { |rows| rows.each { ids << rows.read(Int64) } }
      found << Violation.new(rule, detail, ids) unless ids.empty?
    end

    # Per-space rules that depend on the profile: missing entries for embedded
    # kinds, and undeclared names under a strict profile. Chunks always embed.
    private def check_profiles(scope : Vecstolite::Scope, found : Array(Violation)) : Nil
      missing = [] of Int64
      undeclared = [] of Int64
      space_profiles(scope).each do |space, profile|
        live_nodes = [] of {Int64, String, Int64?}
        scope.query("SELECT id, kind, entry_id FROM kg_node WHERE space IS ? AND valid_to IS NULL", space) do |rows|
          rows.each { live_nodes << {rows.read(Int64), rows.read(String), rows.read(Int64?)} }
        end
        live_nodes.each do |(id, kind, entry)|
          embeds = space ? profile.try(&.kinds[kind]?).try(&.embed) != Profile::Embed::None : kind == CHUNK_KIND
          missing << id if entry.nil? && embeds && (space.nil? || profile.try(&.kinds.has_key?(kind)))
          undeclared << id if profile.try(&.strict?) && !profile.try(&.kinds.has_key?(kind))
        end
        next unless profile.try(&.strict?)
        scope.query("SELECT id, rel FROM kg_edge WHERE space = ? AND valid_to IS NULL", space) do |rows|
          rows.each do
            id = rows.read(Int64)
            undeclared << id unless profile.try(&.relations.has_key?(rows.read(String)))
          end
        end
      end
      found << Violation.new("missing_entry", "live nodes of an embedded kind without an entry", missing) unless missing.empty?
      found << Violation.new("undeclared", "live nodes and edges outside their strict profile", undeclared) unless undeclared.empty?
    end

    # Each space's stored profile, plus shared content (nil space, no profile).
    private def space_profiles(scope : Vecstolite::Scope) : Array({String?, Profile?})
      list = [{nil.as(String?), nil.as(Profile?)}]
      scope.query("SELECT name, profile FROM kg_space ORDER BY name") do |rows|
        rows.each do
          name = rows.read(String)
          list << {name.as(String?), rows.read(String?).try { |json| Profile.from_json(json) }}
        end
      end
      list
    end

    private def space_nodes(scope : Vecstolite::Scope, include_retired : Bool) : Array(Node)
      sql = "SELECT #{NODE_COLUMNS} FROM kg_node n LEFT JOIN kg_source s ON s.id = n.source_id WHERE n.space = ?"
      sql += " AND n.valid_to IS NULL" unless include_retired
      list = [] of Node
      scope.query(sql + " ORDER BY n.id", @space_name) { |rows| rows.each { list << read_node(rows) } }
      list
    end

    private def export_node(scope : Vecstolite::Scope, io : IO, node : Node, include_retired : Bool) : Nil
      io << "\n### #" << node.id << " " << label(node) << "\n"
      flags = [] of String
      flags << "retired" unless node.live?
      flags << "stale" if node.stale
      node.source.try { |uri| flags << "source: #{uri}" }
      io << "\n_" << flags.join(", ") << "_\n" unless flags.empty?
      if (body = node.body) && node.name
        io << "\n" << body.strip << "\n"
      end
      edges = edges(node.id, include_retired).select { |edge| edge.src == node.id }
      return if edges.empty?
      io << "\n"
      edges.each do |edge|
        target = node_by_id(scope, edge.dst)
        io << "- " << edge.rel << " → #" << edge.dst
        target.try { |other| io << " " << other.kind << " " << label(other) }
        io << " (retired)" unless edge.live?
        io << "\n"
      end
    end

    # A one-line label: the name, else the start of the body.
    private def label(node : Node) : String
      text = node.name || node.body.try(&.lines.first?) || ""
      text.size > 60 ? text[0, 57] + "..." : text
    end
  end
end
