require "../spec_helper"

Spectator.describe "Graphstolite::Graph nodes and edges" do
  let(path) { SpecSupport.tmp_db }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder) }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def created(result : Graphstolite::AddResult) : Graphstolite::Node
    result.as(Graphstolite::Created).node
  end

  def count(sql : String) : Int64
    SpecSupport.raw(path) { |db| db.scalar(sql).as(Int64) }
  end

  def live_entries : Int64
    count("SELECT COUNT(*) FROM vecsto_entries WHERE deleted = 0")
  end

  describe "#add" do
    it "creates a live node with an entry" do
      node = created(graph.add("Memory", body: "The cache uses SQLite"))

      expect(node.kind).to eq("Memory")
      expect(node.body).to eq("The cache uses SQLite")
      expect(node.live?).to be_true
      expect(graph.get(node.id)).to eq(node)
      expect(live_entries).to eq(1)
    end

    it "embeds the name when there is no body" do
      created(graph.add("Entity", name: "cache"))
      text = SpecSupport.raw(path) { |db| db.scalar("SELECT text FROM vecsto_entries").as(String) }
      expect(text).to eq("cache")
    end

    it "refuses a node with neither name nor body" do
      expect { graph.add("Entity") }.to raise_error(ArgumentError)
    end

    it "refuses an empty kind" do
      expect { graph.add(" ", name: "x") }.to raise_error(ArgumentError)
    end

    it "keeps props and source" do
      props = JSON.parse(%({"lang": "en"}))
      node = created(graph.add("Memory", body: "hello", props: props, source: "session:1"))

      expect(node.props).to eq(props)
      expect(node.source).to eq("session:1")
    end

    it "creates links in the same call" do
      entity = created(graph.add("Entity", name: "cache"))
      memory = created(graph.add("Memory", body: "flush the cache",
        links: [Graphstolite::Link.new("mentions", entity.id)]))

      edges = graph.edges(memory.id)
      expect(edges.size).to eq(1)
      expect({edges.first.src, edges.first.rel, edges.first.dst}).to eq({memory.id, "mentions", entity.id})
    end

    it "writes nothing when a link target is missing" do
      expect do
        graph.add("Memory", body: "orphan", links: [Graphstolite::Link.new("mentions", 999_i64)])
      end.to raise_error(Graphstolite::NodeNotFound)

      expect(count("SELECT COUNT(*) FROM kg_node")).to eq(0)
      expect(count("SELECT COUNT(*) FROM vecsto_entries")).to eq(0)
    end

    it "stays usable after a refused add" do
      expect { graph.add("Memory", body: "x", supersedes: 42_i64) }.to raise_error(Graphstolite::NodeNotFound)
      created(graph.add("Memory", body: "y"))
      expect(live_entries).to eq(1)
    end

    it "retires the superseded node and links to it" do
      old = created(graph.add("Memory", body: "we use Redis"))
      new = created(graph.add("Memory", body: "we use SQLite", supersedes: old.id))

      expect(graph.get(old.id).try(&.live?)).to be_false
      supersedes = graph.edges(old.id).select { |edge| edge.rel == "supersedes" }
      expect(supersedes.map(&.src)).to eq([new.id])
      expect(live_entries).to eq(1)
    end
  end

  describe "#link" do
    it "connects two live nodes" do
      a = created(graph.add("Entity", name: "a"))
      b = created(graph.add("Entity", name: "b"))
      edge = graph.link(a.id, "depends_on", b.id)

      expect(edge.live?).to be_true
      expect(graph.edges(b.id)).to eq([edge])
    end

    it "refuses a retired node" do
      a = created(graph.add("Entity", name: "a"))
      b = created(graph.add("Entity", name: "b"))
      graph.retire(b.id)

      expect { graph.link(a.id, "depends_on", b.id) }.to raise_error(Graphstolite::NodeNotFound)
    end

    it "refuses an empty relation" do
      a = created(graph.add("Entity", name: "a"))
      expect { graph.link(a.id, "", a.id) }.to raise_error(ArgumentError)
    end
  end

  describe "#update" do
    it "keeps the node id and replaces the entry" do
      node = created(graph.add("Chunk", body: "old text"))
      before = SpecSupport.raw(path) { |db| db.scalar("SELECT entry_id FROM kg_node WHERE id = ?", node.id).as(Int64) }

      updated = graph.update(node.id, "new text")
      after = SpecSupport.raw(path) { |db| db.scalar("SELECT entry_id FROM kg_node WHERE id = ?", node.id).as(Int64) }

      expect(updated.id).to eq(node.id)
      expect(updated.body).to eq("new text")
      expect(after).not_to eq(before)
      expect(live_entries).to eq(1)
      expect(count("SELECT COUNT(*) FROM vecsto_entries WHERE deleted = 1")).to eq(1)
    end

    it "refuses a retired node" do
      node = created(graph.add("Chunk", body: "text"))
      graph.retire(node.id)
      expect { graph.update(node.id, "again") }.to raise_error(Graphstolite::NodeNotFound)
    end
  end

  describe "#retire" do
    it "keeps the body, retires edges, and tombstones the entry" do
      entity = created(graph.add("Entity", name: "cache"))
      memory = created(graph.add("Memory", body: "flush the cache",
        links: [Graphstolite::Link.new("mentions", entity.id)]))

      graph.retire(memory.id)
      retired = graph.get(memory.id).as(Graphstolite::Node)

      expect(retired.live?).to be_false
      expect(retired.body).to eq("flush the cache")
      expect(graph.edges(entity.id)).to be_empty
      expect(graph.edges(entity.id, include_retired: true).size).to eq(1)
      expect(live_entries).to eq(1)
    end

    it "records the replacement" do
      old = created(graph.add("Fact", body: "v1"))
      new = created(graph.add("Fact", body: "v2"))
      graph.retire(old.id, replaced_by: new.id)

      expect(graph.edges(new.id).map(&.rel)).to eq(["supersedes"])
    end

    it "refuses a node replacing itself" do
      node = created(graph.add("Fact", body: "v1"))
      expect { graph.retire(node.id, replaced_by: node.id) }.to raise_error(ArgumentError)
    end
  end

  it "refuses writes on a readonly graph" do
    graph.close
    Graphstolite::Graph.open(path, SpecSupport.embedder, readonly: true) do |readonly|
      expect { readonly.add("Memory", body: "nope") }.to raise_error(Exception)
    end
  end
end
