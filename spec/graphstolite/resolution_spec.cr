require "../spec_helper"

# Thresholds are set against LexicalEmbedder cosines measured for these
# phrases: "authentication service" to "... layer" is 0.816, and
# "authentication" to "authentication service" is 0.707.
Spectator.describe "Graphstolite::Graph resolution" do
  let(path) { SpecSupport.tmp_db }
  let(profile) do
    Graphstolite::Profile.from_yaml(<<-YAML)
      name: resolve
      kinds:
        Entity: { embed: name, resolve_by: [name, alias], match: 0.8, ambiguous: 0.6 }
        Note:   { embed: body }
        Topic:  { embed: name }
      relations:
        mentions:   { from: [Note], to: [Entity] }
        related_to: { from: [Entity], to: [Entity] }
        about:      { from: [Note], to: [Entity, Topic] }
      YAML
  end
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder, profile: profile) }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def node_of(result : Graphstolite::AddResult) : Graphstolite::Node
    case result
    when Graphstolite::Created, Graphstolite::Matched then result.node
    else                                                   raise "expected a node, got #{result}"
    end
  end

  def count_kind(kind : String) : Int64
    SpecSupport.raw(path) { |db| db.scalar("SELECT COUNT(*) FROM kg_node WHERE kind = ?", kind).as(Int64) }
  end

  describe "#add" do
    it "matches an existing node by name, ignoring case" do
      first = node_of(graph.add("Entity", name: "cache"))
      result = graph.add("Entity", name: "Cache")

      expect(result).to be_a(Graphstolite::Matched)
      expect(node_of(result).id).to eq(first.id)
      expect(result.as(Graphstolite::Matched).score).to eq(1.0)
      expect(count_kind("Entity")).to eq(1)
    end

    it "matches by alias" do
      first = node_of(graph.add("Entity", name: "authentication service", aliases: ["auth"]))
      expect(node_of(graph.add("Entity", name: "AUTH")).id).to eq(first.id)
    end

    it "adds an alias to an existing node" do
      first = node_of(graph.add("Entity", name: "payment gateway"))
      graph.alias(first.id, "pg")
      expect(node_of(graph.add("Entity", name: "pg")).id).to eq(first.id)
    end

    it "matches by similarity at or above the match threshold" do
      first = node_of(graph.add("Entity", name: "authentication service"))
      result = graph.add("Entity", name: "authentication service layer")

      expect(result).to be_a(Graphstolite::Matched)
      expect(node_of(result).id).to eq(first.id)
      expect(result.as(Graphstolite::Matched).score).to be_close(0.816, 0.01)
    end

    it "reports candidates between the thresholds and writes nothing" do
      first = node_of(graph.add("Entity", name: "authentication service"))
      result = graph.add("Entity", name: "authentication")

      expect(result).to be_a(Graphstolite::Ambiguous)
      expect(result.as(Graphstolite::Ambiguous).candidates.map(&.id)).to eq([first.id])
      expect(count_kind("Entity")).to eq(1)
    end

    it "creates when nothing is close" do
      node_of(graph.add("Entity", name: "cache"))
      expect(graph.add("Entity", name: "billing")).to be_a(Graphstolite::Created)
    end

    it "creates when told not to resolve" do
      node_of(graph.add("Entity", name: "cache"))
      expect(graph.add("Entity", name: "cache", resolve: false)).to be_a(Graphstolite::Created)
      expect(count_kind("Entity")).to eq(2)
    end

    it "does not resolve kinds without resolve_by" do
      graph.add("Note", body: "same text")
      expect(graph.add("Note", body: "same text")).to be_a(Graphstolite::Created)
    end

    it "adds links to a matched node without repeating edges" do
      a = node_of(graph.add("Entity", name: "cache"))
      b = node_of(graph.add("Entity", name: "sqlite"))
      graph.add("Entity", name: "cache", links: [Graphstolite::Link.new("related_to", b.id)])
      graph.add("Entity", name: "Cache", links: [Graphstolite::Link.new("related_to", b.id)])

      expect(graph.edges(a.id).size).to eq(1)
    end

    it "resolves only within its own space" do
      node_of(graph.space("other", profile: profile).add("Entity", name: "cache"))
      expect(graph.add("Entity", name: "cache")).to be_a(Graphstolite::Created)
    end

    it "ignores retired nodes" do
      old = node_of(graph.add("Entity", name: "cache"))
      graph.retire(old.id)
      expect(graph.add("Entity", name: "cache")).to be_a(Graphstolite::Created)
    end
  end

  describe "links by name" do
    it "resolves an existing target by name" do
      entity = node_of(graph.add("Entity", name: "cache"))
      note = node_of(graph.add("Note", body: "flush it", links: [Graphstolite::Link.new("mentions", "Cache")]))

      expect(graph.edges(note.id).map(&.dst)).to eq([entity.id])
    end

    it "creates a missing target, inferring its kind from the relation" do
      note = node_of(graph.add("Note", body: "uses sqlite", links: [Graphstolite::Link.new("mentions", "sqlite")]))
      target = graph.get(graph.edges(note.id).first.dst).as(Graphstolite::Node)

      expect({target.kind, target.name}).to eq({"Entity", "sqlite"})
    end

    it "creates a name repeated in one call once" do
      graph.add("Note", body: "x", links: [
        Graphstolite::Link.new("mentions", "cache"),
        Graphstolite::Link.new("mentions", "CACHE"),
      ])
      expect(count_kind("Entity")).to eq(1)
    end

    it "needs a kind when the relation allows several" do
      expect do
        graph.add("Note", body: "x", links: [Graphstolite::Link.new("about", "caching")])
      end.to raise_error(Graphstolite::ValidationError, /give the link a kind/)

      graph.add("Note", body: "x", links: [Graphstolite::Link.new("about", "caching", kind: "Topic")])
      expect(count_kind("Topic")).to eq(1)
    end

    it "matches a kind without resolve_by by exact name only" do
      graph.add("Note", body: "a", links: [Graphstolite::Link.new("about", "caching", kind: "Topic")])
      graph.add("Note", body: "b", links: [Graphstolite::Link.new("about", "Caching", kind: "Topic")])
      expect(count_kind("Topic")).to eq(1)
    end

    it "refuses an ambiguous name, listing candidates, and writes nothing" do
      entity = node_of(graph.add("Entity", name: "authentication service"))
      expect do
        graph.add("Note", body: "x", links: [Graphstolite::Link.new("mentions", "authentication")])
      end.to raise_error(Graphstolite::ValidationError, /##{entity.id} authentication service/)
      expect(count_kind("Note")).to eq(0)
    end
  end
end
