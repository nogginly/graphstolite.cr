module Graphstolite
  class Graph
    # Neighbours followed per node and step during expansion, so a hub cannot
    # return everything linked to it.
    HUB_CAP = 20

    # Relations never followed unless named in `rels`, whatever the profile says.
    private HISTORY_RELATIONS = %w[supersedes]

    # Finds the nodes most relevant to *query* in this space and in shared
    # content, best first.
    #
    # Similarity seeds are restricted to live nodes of *kinds* (all kinds when
    # nil) scoring above *min_similarity*; a vector search always returns its
    # nearest entries, related or not. With *depth* above 0, their neighbours are added, scored by the
    # originating seed's similarity times the profile's `hop_decay` per hop. Neighbours without a body
    # connect results but are not returned themselves.
    #
    # Steps:
    # 1. Embed the query, outside any transaction.
    # 2. In one read: build the allowed entry set, search it, map entries to
    #    nodes, and expand.
    # 3. Rank, drop bridges, and trim to *k*.
    # 4. Record use of the returned nodes, in a separate write, unless readonly.
    def find(query : String, kinds : Array(String)? = nil, k : Int32 = 5,
             depth : Int32 = 0, include_retired : Bool = false, min_similarity : Float64 = 0.0) : Array(Hit)
      raise ArgumentError.new("k must be positive") unless k > 0
      raise ArgumentError.new("depth must not be negative") if depth < 0
      vector = @adapter.embed(query)

      hits = @adapter.read do |scope|
        allowed = allowed_entries(scope, kinds)
        if allowed.empty?
          [] of Hit
        else
          results = @adapter.search(vector, depth > 0 ? k * 2 : k, allowed).select { |(_, score)| score > min_similarity }
          seeds = seed_scores(scope, results)
          reached = depth > 0 ? walk(scope, seeds.keys, nil, depth, include_retired, k * HUB_CAP).first : {} of Int64 => Reach
          rank(scope, seeds, reached).first(k)
        end
      end
      touch(hits)
      hits
    end

    # The neighbourhood of *ids* up to *depth* hops, over *rels* (when nil, all
    # but history relations and those the profile marks `traverse: false`). Returns at most *limit* nodes, including the
    # starting ones, and the edges between returned nodes.
    def expand(ids : Array(Int64), rels : Array(String)? = nil, depth : Int32 = 1,
               limit : Int32 = 50, include_retired : Bool = false) : Subgraph
      raise ArgumentError.new("depth must not be negative") if depth < 0
      @adapter.read do |scope|
        start = ids.select { |id| node_by_id(scope, id) }
        reached, truncated = walk(scope, start, rels, depth, include_retired, limit)
        nodes = (start + reached.keys).uniq.first(limit).compact_map { |id| node_by_id(scope, id) }
        Subgraph.new(nodes, edges_among(scope, nodes.map(&.id), rels, include_retired), truncated)
      end
    end

    # Entry ids of live nodes of this space and of shared content, of *kinds*.
    # With *own_only*, shared content is left out.
    private def allowed_entries(scope : Vecstolite::Scope, kinds : Array(String)?, own_only : Bool = false) : Set(Int64)
      sql = "SELECT entry_id FROM kg_node WHERE entry_id IS NOT NULL AND valid_to IS NULL " +
            (own_only ? "AND space = ?" : "AND (space = ? OR space IS NULL)")
      args = [@space_name] of DB::Any
      if kinds
        return Set(Int64).new if kinds.empty?
        sql += " AND kind IN (SELECT value FROM json_each(?))"
        args << kinds.to_json
      end
      ids = Set(Int64).new
      scope.query(sql, args: args) { |rows| rows.each { ids << rows.read(Int64) } }
      ids
    end

    # Node id to similarity, for search results.
    private def seed_scores(scope : Vecstolite::Scope, results : Array({Int64, Float64})) : Hash(Int64, Float64)
      by_entry = results.to_h
      scores = {} of Int64 => Float64
      scope.query("SELECT id, entry_id FROM kg_node WHERE entry_id IN (SELECT value FROM json_each(?))",
        by_entry.keys.to_json) do |rows|
        rows.each do
          id = rows.read(Int64)
          scores[id] = by_entry[rows.read(Int64)]
        end
      end
      scores
    end

    # How a walk reached a node: hops from the start, why, and which starting
    # node it descends from.
    private record Reach, hops : Int32, reason : String, origin : Int64

    # Breadth-first walk from *start*. Returns each reached node (not in
    # *start*) and whether *limit* stopped the walk.
    #
    # Steps, per hop:
    # 1. For each frontier node, read up to `HUB_CAP` live edges of this space
    #    or shared content, newest first, in either direction.
    # 2. Keep the far ends that are visible, not yet seen, and live unless
    #    *include_retired*.
    # 3. Stop when *depth* hops are done, the frontier is empty, or *limit*
    #    nodes have been reached.
    private def walk(scope : Vecstolite::Scope, start : Array(Int64), rels : Array(String)?,
                     depth : Int32, include_retired : Bool, limit : Int32) : {Hash(Int64, Reach), Bool}
      reached = {} of Int64 => Reach
      seen = start.to_set
      frontier = start
      (1..depth).each do |hops|
        following = [] of Int64
        frontier.each do |from|
          neighbours(scope, from, rels, include_retired).each do |target, reason|
            next if seen.includes?(target)
            return {reached, true} if seen.size >= limit
            seen << target
            reached[target] = Reach.new(hops, reason, reached[from]?.try(&.origin) || from)
            following << target
          end
        end
        frontier = following
        break if frontier.empty?
      end
      {reached, false}
    end

    private def neighbours(scope : Vecstolite::Scope, from : Int64, rels : Array(String)?,
                           include_retired : Bool) : Array({Int64, String})
      sql = <<-SQL
        SELECT CASE WHEN e.src = ? THEN e.dst ELSE e.src END, e.rel, e.src = ?
        FROM kg_edge e
        JOIN kg_node n ON n.id = CASE WHEN e.src = ? THEN e.dst ELSE e.src END
        WHERE (e.src = ? OR e.dst = ?)
          AND (e.space = ? OR e.space IS NULL)
          AND (n.space = ? OR n.space IS NULL)
        SQL
      args = [from, from, from, from, from, @space_name, @space_name] of DB::Any
      sql += " AND e.valid_to IS NULL AND n.valid_to IS NULL" unless include_retired
      if rels
        sql += " AND e.rel IN (SELECT value FROM json_each(?))"
        args << rels.to_json
      else
        sql += " AND e.rel NOT IN (SELECT value FROM json_each(?))"
        args << (HISTORY_RELATIONS + @profile.held_back_relations).uniq.to_json
      end
      sql += " ORDER BY e.id DESC LIMIT ?"
      args << HUB_CAP

      list = [] of {Int64, String}
      scope.query(sql, args: args) do |rows|
        rows.each do
          to = rows.read(Int64)
          rel = rows.read(String)
          outgoing = rows.read(Bool)
          list << {to, outgoing ? "#{rel} of ##{from}" : "#{rel} ##{from}"}
        end
      end
      list
    end

    private def edges_among(scope : Vecstolite::Scope, ids : Array(Int64), rels : Array(String)?,
                            include_retired : Bool) : Array(Edge)
      sql = "SELECT #{EDGE_COLUMNS} FROM kg_edge WHERE src IN (SELECT value FROM json_each(?)) " \
            "AND dst IN (SELECT value FROM json_each(?)) AND (space = ? OR space IS NULL)"
      args = [ids.to_json, ids.to_json, @space_name] of DB::Any
      sql += " AND valid_to IS NULL" unless include_retired
      if rels
        sql += " AND rel IN (SELECT value FROM json_each(?))"
        args << rels.to_json
      end
      list = [] of Edge
      scope.query(sql + " ORDER BY id", args: args) { |rows| rows.each { list << read_edge(rows) } }
      list
    end

    # Seeds score their similarity; reached nodes score their origin seed's
    # similarity times `hop_decay` per hop. Reached nodes without a body are bridges and
    # are dropped.
    private def rank(scope : Vecstolite::Scope, seeds : Hash(Int64, Float64),
                     reached : Hash(Int64, Reach)) : Array(Hit)
      hits = [] of Hit
      seeds.each do |id, similarity|
        node_by_id(scope, id).try { |node| hits << Hit.new(node, similarity, 0, "similar #{similarity.round(2)}") }
      end
      reached.each do |id, reach|
        next if seeds.has_key?(id)
        node = node_by_id(scope, id)
        next unless node && node.body
        hits << Hit.new(node, seeds.fetch(reach.origin, 0.0) * @profile.scoring.hop_decay ** reach.hops, reach.hops, reach.reason)
      end
      hits.sort_by! { |hit| {-hit.score, hit.node.id} }
    end

    private def touch(hits : Array(Hit)) : Nil
      return if hits.empty? || readonly?
      ids = hits.map(&.node.id).to_json
      @adapter.transaction do |scope|
        scope.exec "UPDATE kg_node SET last_used_at = ? WHERE id IN (SELECT value FROM json_each(?))",
          Time.utc.to_unix, ids
      end
    end
  end
end
