require "../spec_helper"

Spectator.describe "Graphstolite::Graph maintenance" do
  let(path) { SpecSupport.tmp_db }
  let(memory) { Graphstolite::Profile.builtin("memory") }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder, profile: memory) }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def id_of(result : Graphstolite::AddResult) : Int64
    result.as(Graphstolite::Created).node.id
  end

  # Breaks the file directly, bypassing Graphstolite and foreign keys.
  def raw(sql : String, *args) : Nil
    graph # creates the kg tables first
    SpecSupport.raw(path) do |db|
      db.exec "PRAGMA foreign_keys = OFF"
      db.exec sql, *args
    end
  end

  def rules : Array(String)
    graph.verify.map(&.rule)
  end

  # A small graph using every feature: spaces, links, supersede, update,
  # retire, ingest and re-ingest.
  def populate : Nil
    graph.ingest("docs/a.md", "Alpha cache design.\n\nBravo sqlite storage.")
    chunk = graph.find("sqlite storage", kinds: ["Chunk"], k: 1).first.node.id
    entity = id_of(graph.add("Entity", name: "cache"))
    old = id_of(graph.add("Memory", body: "cache uses redis", links: [Graphstolite::Link.new("mentions", entity)]))
    graph.add("Memory", body: "cache uses sqlite", supersedes: old,
      links: [Graphstolite::Link.new("mentions", entity), Graphstolite::Link.new("cites", chunk)])
    fact = id_of(graph.add("Fact", body: "flush before schema changes"))
    graph.update(fact, "flush the cache before schema changes")
    graph.retire(id_of(graph.add("Fact", body: "temporary")))
    graph.space("scratch").add("Idea", body: "maybe")
    graph.ingest("docs/a.md", "Alpha cache redesign.")
  end

  describe "#verify" do
    it "finds nothing wrong after normal use" do
      populate
      expect(graph.verify).to be_empty
    end

    it "finds nothing wrong after compaction, and search still works" do
      populate
      graph.compact

      expect(graph.verify).to be_empty
      expect(graph.maintain.tombstones).to eq(0)
      expect(graph.find("flush the cache", kinds: ["Fact"], k: 1).first.node.body).to eq("flush the cache before schema changes")
    end

    it "reports an edge naming a missing node" do
      a = id_of(graph.add("Entity", name: "a"))
      b = id_of(graph.add("Entity", name: "b"))
      graph.link(a, "related_to", b)
      raw "DELETE FROM kg_node WHERE id = ?", b

      expect(rules).to contain("dangling_edge")
    end

    it "reports a live node whose entry was deleted, and the reverse" do
      id = id_of(graph.add("Fact", body: "x"))
      raw "UPDATE vecsto_entries SET deleted = 1"
      expect(rules).to contain("dead_entry")

      raw "UPDATE kg_node SET valid_to = 1 WHERE id = ?", id
      expect(rules).to contain("retired_entry")
    end

    it "reports a live entry no node owns, unless told the file is shared" do
      id = id_of(graph.add("Fact", body: "x"))
      raw "UPDATE kg_node SET entry_id = NULL WHERE id = ?", id

      expect(rules).to contain("orphan_entry")
      expect(rules).to contain("missing_entry")
      expect(graph.verify(owns_all_entries: false).map(&.rule)).not_to contain("orphan_entry")
    end

    it "reports a live edge to a retired node, but not supersedes" do
      a = id_of(graph.add("Entity", name: "a"))
      b = id_of(graph.add("Entity", name: "b"))
      graph.link(a, "related_to", b)
      raw "UPDATE kg_node SET valid_to = 1, entry_id = NULL WHERE id = ?", b

      expect(graph.verify.find! { |violation| violation.rule == "edge_to_retired" }.ids.size).to eq(1)
    end

    it "reports an edge reaching into another space" do
      mine = id_of(graph.add("Fact", body: "mine"))
      theirs = id_of(graph.space("other").add("Fact", body: "theirs"))
      raw "INSERT INTO kg_edge (space, src, rel, dst, valid_from) VALUES ('default', ?, 'mentions', ?, 0)", mine, theirs

      expect(rules).to contain("cross_space_edge")
    end

    it "reports names outside a strict profile" do
      raw "INSERT INTO kg_node (space, kind, name, valid_from) VALUES ('default', 'Task', 't', 0)"
      expect(rules).to contain("undeclared")
    end
  end

  describe "#maintain" do
    it "does not recommend compaction for a few tombstones" do
      populate
      advice = graph.maintain

      expect(advice.tombstones).to be > 0
      expect(advice.compact_recommended).to be_false
      expect(advice.reason).to contain("fewer than")
    end

    it "recommends compaction when tombstones dominate" do
      ids = (1..120).map { |i| id_of(graph.add("Fact", body: "fact #{i}")) }
      ids.each { |id| graph.retire(id) }
      advice = graph.maintain

      expect(advice.compact_recommended).to be_true
      expect({advice.live_entries, advice.tombstones}).to eq({0, 120})
    end
  end

  describe "#export_markdown" do
    it "writes the space grouped by kind with flags and edges" do
      entity = id_of(graph.add("Entity", name: "cache"))
      note = id_of(graph.add("Memory", body: "cache uses sqlite", source: "session:1",
        links: [Graphstolite::Link.new("mentions", entity)]))
      graph.space("other").add("Idea", body: "not exported")

      io = IO::Memory.new
      graph.export_markdown(io)
      text = io.to_s

      expect(text).to start_with("# default\n\nProfile: memory (strict)\n")
      expect(text).to contain("## Entity\n\n### ##{entity} cache\n")
      expect(text).to contain("### ##{note} cache uses sqlite\n\n_source: session:1_\n")
      expect(text).to contain("- mentions → ##{entity} Entity cache\n")
      expect(text).not_to contain("not exported")
    end

    it "includes retired nodes only when asked" do
      id = id_of(graph.add("Fact", body: "old fact"))
      graph.retire(id)

      plain = IO::Memory.new
      graph.export_markdown(plain)
      full = IO::Memory.new
      graph.export_markdown(full, include_retired: true)

      expect(plain.to_s).not_to contain("old fact")
      expect(full.to_s).to contain("_retired_")
    end
  end
end
