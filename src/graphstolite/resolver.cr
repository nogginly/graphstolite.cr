module Graphstolite
  class Graph
    # Most candidates `Ambiguous` reports.
    private MAX_CANDIDATES = 5

    # The node `add` writes, once validated, embedded and resolved.
    private record Draft, kind : String, name : String?, body : String?, props : JSON::Any?,
      text : String?, vector : Vecstolite::Embedding?, source : String?, supersedes : Int64?,
      aliases : Array(String)

    # A link target after planning: an existing node, or a node to create.
    private record Target, id : Int64?, kind : String, name : String?, text : String?,
      vector : Vecstolite::Embedding?

    # Looks for an existing live node of *kind* in this space that *name* or
    # *vector* identifies, per the kind's `resolve_by`, `match` and
    # `ambiguous`. Returns nil when the kind does not resolve or nothing is
    # close enough.
    #
    # Steps:
    # 1. Exact: a node whose name, or one of whose aliases, equals *name*,
    #    ignoring case. Score 1.0.
    # 2. Similar: the nearest nodes of *kind* by embedding. The allowed set is
    #    one kind in one space, usually small, so the store scans it exactly.
    # 3. Best at or above `match` is a match; others at or above `ambiguous`
    #    are candidates.
    private def resolve_node(kind : String, name : String?, vector : Vecstolite::Embedding?) : Matched | Ambiguous?
      spec = @profile.kinds[kind]?
      return if spec.nil? || spec.resolve_by.empty?
      @adapter.read do |scope|
        if name
          exact_match(scope, kind, name, spec.resolve_by).try { |node| return Matched.new(node, 1.0) }
        end
        next unless vector
        allowed = allowed_entries(scope, [kind], own_only: true)
        next if allowed.empty?
        close = seed_scores(scope, @adapter.search(vector, MAX_CANDIDATES, allowed))
          .reject { |_, score| score < spec.ambiguous }
          .to_a.sort_by! { |(id, score)| {-score, id} }
        next if close.empty?
        best_id, best_score = close.first
        next Matched.new(node_by_id(scope, best_id).as(Node), best_score) if best_score >= spec.match
        Ambiguous.new(close.compact_map { |(id, _)| node_by_id(scope, id) })
      end
    end

    private def exact_match(scope : Vecstolite::Scope, kind : String, name : String,
                            fields : Array(String)) : Node?
      conditions = [] of String
      conditions << "n.name = ? COLLATE NOCASE" if fields.includes?("name")
      conditions << "n.id IN (SELECT node_id FROM kg_alias WHERE alias = ?)" if fields.includes?("alias")
      return if conditions.empty?
      sql = "SELECT n.id FROM kg_node n WHERE n.space = ? AND n.kind = ? AND n.valid_to IS NULL " \
            "AND (#{conditions.join(" OR ")}) ORDER BY n.id LIMIT 1"
      args = [@space_name, kind] of DB::Any
      conditions.size.times { args << name }
      scope.query_one?(sql, args: args, as: Int64).try { |id| node_by_id(scope, id) }
    end

    # Resolves each link's target before the write transaction, embedding new
    # names outside it. Names repeated in one call, ignoring case, become one
    # target. A name that is ambiguous raises `ValidationError` listing the
    # candidates.
    private def plan_targets(kind : String, links : Array(Link)) : Array(Target)
      planned = {} of {String, String} => Target
      links.map do |link|
        case to = link.to
        when Int64
          Target.new(to, "", nil, nil, nil)
        else
          target_kind = link.kind || only_target_kind(link.rel, kind)
          precheck_names(target_kind, [] of String)
          planned[{target_kind, to.downcase}] ||= plan_named(target_kind, to)
        end
      end
    end

    private def plan_named(kind : String, name : String) : Target
      text = embed_text(kind, name, nil)
      vector = text.try { |content| @adapter.embed(content) }
      found = resolve_node(kind, name, vector)
      found ||= @adapter.read { |scope| exact_match(scope, kind, name, ["name"]) }.try { |node| Matched.new(node, 1.0) }
      case found
      when Matched
        Target.new(found.node.id, kind, name, nil, nil)
      when Ambiguous
        listed = found.candidates.map { |node| "##{node.id} #{node.name || node.body}" }.join(", ")
        raise ValidationError.new("'#{name}' matches several #{kind} nodes: #{listed}.", "link by id instead.")
      else
        Target.new(nil, kind, name, text, vector)
      end
    end

    # The one kind *rel* allows as a target, for a link given by name.
    private def only_target_kind(rel : String, from_kind : String) : String
      kinds = @profile.relations[rel]?.try(&.to)
      return kinds.first if kinds && kinds.size == 1
      raise ValidationError.new("link '#{rel}' from #{from_kind} names its target, but the target kind is unclear.",
        "give the link a kind, or link by id.")
    end

    # The write half of `add`. Every check precedes the first store write.
    private def write_add(scope : Vecstolite::Scope, draft : Draft, links : Array(Link),
                          targets : Array(Target), matched : Matched?) : Int64
      now = Time.utc.to_unix
      register_space(scope, now)
      check_kind(scope, draft.kind, now)
      targets.each_with_index do |target, index|
        target_kind = target.id.try { |id| linkable(scope, id)[1] } || target.kind
        check_kind(scope, target_kind, now) unless target.id
        check_relation(scope, links[index].rel, draft.kind, target_kind, now)
      end
      draft.supersedes.try { |old| owned_entry(scope, old) }
      source_id = draft.source.try { |uri| ensure_source(scope, uri, now) }

      target_ids = create_targets(scope, targets, source_id, now)
      node_id = matched.try(&.node.id) ||
                insert_node(scope, draft.kind, draft.name, draft.body, draft.props, draft.text, draft.vector, source_id, now)
      draft.aliases.each { |name_alias| add_alias(scope, node_id, name_alias) }
      links.each_with_index do |link, index|
        next if matched && live_edge?(scope, node_id, link.rel, target_ids[index])
        insert_edge(scope, node_id, link.rel, target_ids[index], link.props, source_id, now)
      end
      draft.supersedes.try { |old| retire_node(scope, old, node_id, now) }
      node_id
    end

    private def create_targets(scope : Vecstolite::Scope, targets : Array(Target), source_id : Int64?,
                               now : Int64) : Array(Int64)
      created = {} of Target => Int64
      targets.map do |target|
        target.id || (created[target] ||= insert_node(scope, target.kind, target.name, nil, nil,
          target.text, target.vector, source_id, now))
      end
    end

    private def insert_node(scope : Vecstolite::Scope, kind : String, name : String?, body : String?,
                            props : JSON::Any?, text : String?, vector : Vecstolite::Embedding?,
                            source_id : Int64?, now : Int64) : Int64
      entry_id = (content = text) && (embedding = vector) ? @adapter.add_entry(content, embedding) : nil
      scope.exec(
        "INSERT INTO kg_node (space, kind, name, body, props, entry_id, source_id, valid_from) " \
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        @space_name, kind, name, body, props.try(&.to_json), entry_id, source_id, now).last_insert_id
    end

    private def add_alias(scope : Vecstolite::Scope, id : Int64, name : String) : Nil
      scope.exec "INSERT OR IGNORE INTO kg_alias (node_id, alias) VALUES (?, ?)", id, name.strip
    end

    private def live_edge?(scope : Vecstolite::Scope, src : Int64, rel : String, dst : Int64) : Bool
      scope.scalar("SELECT COUNT(*) FROM kg_edge WHERE src = ? AND rel = ? AND dst = ? AND space = ? " \
                   "AND valid_to IS NULL", src, rel, dst, @space_name).as(Int64) > 0
    end
  end
end
