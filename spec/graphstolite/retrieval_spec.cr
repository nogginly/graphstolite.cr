require "../spec_helper"

# LexicalEmbedder scores by shared words, so queries below reuse words from the
# node they should match.
Spectator.describe "Graphstolite::Graph retrieval" do
  let(path) { SpecSupport.tmp_db }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder) }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def add(kind : String, name : String? = nil, body : String? = nil,
          links : Array(Graphstolite::Link) = [] of Graphstolite::Link,
          on : Graphstolite::Graph? = nil) : Int64
    (on || graph).add(kind, name: name, body: body, links: links).as(Graphstolite::Created).node.id
  end

  def mentions(id : Int64) : Array(Graphstolite::Link)
    [Graphstolite::Link.new("mentions", id)]
  end

  describe "#find" do
    it "returns the most similar node first" do
      cache = add("Memory", body: "sqlite cache flush policy")
      add("Memory", body: "weekly team meeting notes")

      hits = graph.find("cache flush policy", k: 1)
      expect(hits.map(&.node.id)).to eq([cache])
      expect(hits.first.hops).to eq(0)
      expect(hits.first.reason).to start_with("similar")
    end

    it "restricts seeds to the given kinds" do
      add("Memory", body: "redis cache server")
      fact = add("Fact", body: "redis cache removed")

      expect(graph.find("redis cache", kinds: ["Fact"]).map(&.node.id)).to eq([fact])
      expect(graph.find("redis cache", kinds: [] of String)).to be_empty
    end

    it "skips retired nodes" do
      old = add("Fact", body: "cache uses redis")
      graph.retire(old)

      expect(graph.find("cache uses redis")).to be_empty
    end

    it "searches its own space but not other spaces" do
      add("Fact", body: "cache design notes", on: graph.space("other"))
      mine = add("Fact", body: "cache design decisions")

      expect(graph.find("cache design", k: 10).map(&.node.id)).to eq([mine])
    end

    it "adds neighbours when depth is positive, decaying their score" do
      entity = add("Entity", name: "cache")
      memory = add("Memory", body: "we chose sqlite for the cache", links: mentions(entity))
      fact = add("Fact", body: "flush before schema changes", links: mentions(entity))

      expect(graph.find("we chose sqlite", k: 5).map(&.node.id)).to eq([memory])

      hits = graph.find("we chose sqlite", k: 5, depth: 2)
      seed = hits.find! { |hit| hit.node.id == memory }
      reached = hits.find! { |hit| hit.node.id == fact }
      expect(reached.hops).to eq(2)
      expect(reached.score).to be_close(seed.score * 0.25, 1e-9)
      expect(reached.reason).to eq("mentions ##{entity}")
    end

    it "does not return bodiless bridge nodes reached by expansion" do
      entity = add("Entity", name: "cache")
      add("Memory", body: "we chose sqlite", links: mentions(entity))

      ids = graph.find("we chose sqlite", k: 5, depth: 1, kinds: ["Memory"]).map(&.node.id)
      expect(ids).not_to contain(entity)
    end

    it "records use of returned nodes" do
      id = add("Fact", body: "cache flush policy")
      graph.find("cache flush policy")

      used = SpecSupport.raw(path) { |db| db.scalar("SELECT last_used_at FROM kg_node WHERE id = ?", id) }
      expect(used).not_to be_nil
    end

    it "works on a readonly graph without recording use" do
      id = add("Fact", body: "cache flush policy")
      graph.close
      Graphstolite::Graph.open(path, SpecSupport.embedder, readonly: true) do |readonly|
        expect(readonly.find("cache flush policy").map(&.node.id)).to eq([id])
      end
      used = SpecSupport.raw(path) { |db| db.scalar("SELECT last_used_at FROM kg_node WHERE id = ?", id) }
      expect(used).to be_nil
    end

    it "refuses a non-positive k" do
      expect { graph.find("x", k: 0) }.to raise_error(ArgumentError)
    end
  end

  describe "#expand" do
    it "returns the neighbourhood and its edges" do
      entity = add("Entity", name: "cache")
      memory = add("Memory", body: "a", links: mentions(entity))

      sub = graph.expand([entity])
      expect(sub.nodes.map(&.id).sort!).to eq([entity, memory].sort)
      expect(sub.edges.size).to eq(1)
      expect(sub.truncated).to be_false
    end

    it "caps neighbours per node" do
      entity = add("Entity", name: "hub")
      30.times { |i| add("Memory", body: "note #{i}", links: mentions(entity)) }

      sub = graph.expand([entity], limit: 100)
      expect(sub.nodes.size).to eq(Graphstolite::Graph::HUB_CAP + 1)
    end

    it "marks a walk cut short by the limit" do
      entity = add("Entity", name: "hub")
      5.times { |i| add("Memory", body: "note #{i}", links: mentions(entity)) }

      sub = graph.expand([entity], limit: 3)
      expect(sub.nodes.size).to eq(3)
      expect(sub.truncated).to be_true
    end

    it "follows only the named relations" do
      a = add("Entity", name: "a")
      b = add("Entity", name: "b")
      c = add("Entity", name: "c")
      graph.link(a, "depends_on", b)
      graph.link(a, "related_to", c)

      expect(graph.expand([a], rels: ["depends_on"]).nodes.map(&.id).sort!).to eq([a, b].sort)
    end

    it "skips history relations unless named" do
      old = add("Fact", body: "v1")
      new = graph.add("Fact", body: "v2", supersedes: old).as(Graphstolite::Created).node.id

      expect(graph.expand([new]).nodes.map(&.id)).to eq([new])
      expect(graph.expand([new], rels: ["supersedes"], include_retired: true).nodes.map(&.id).sort!).to eq([old, new].sort)
    end

    it "ignores starting ids from other spaces" do
      theirs = add("Fact", body: "theirs", on: graph.space("other"))
      expect(graph.expand([theirs]).nodes).to be_empty
    end
  end
end
