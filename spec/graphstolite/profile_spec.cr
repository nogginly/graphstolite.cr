require "../spec_helper"

Spectator.describe Graphstolite::Profile do
  it "loads every built-in profile" do
    %w[memory research open].each do |name|
      expect(Graphstolite::Profile.builtin(name).name).to eq(name)
    end
  end

  it "names the built-ins when asked for an unknown one" do
    expect { Graphstolite::Profile.builtin("nope") }.to raise_error(ArgumentError, /memory, research, open/)
  end

  it "round-trips through JSON" do
    memory = Graphstolite::Profile.builtin("memory")
    expect(Graphstolite::Profile.from_json(memory.to_json)).to eq(memory)
  end

  it "applies defaults to sparse YAML" do
    profile = Graphstolite::Profile.from_yaml("name: tiny\nkinds:\n  Note: {}\n")
    expect(profile.strict?).to be_true
    expect(profile.kinds["Note"].embed).to eq(Graphstolite::Profile::Embed::Body)
    expect(profile.scoring.hop_decay).to eq(0.5)
  end

  it "refuses a strict relation naming an undeclared kind" do
    yaml = "name: bad\nkinds:\n  A: {}\nrelations:\n  r: { from: [A], to: [B] }\n"
    expect { Graphstolite::Profile.from_yaml(yaml) }.to raise_error(ArgumentError, /undeclared kind 'B'/)
  end

  it "lists relations held back from traversal" do
    expect(Graphstolite::Profile.builtin("memory").held_back_relations).to eq(["supersedes"])
  end
end

Spectator.describe "Graphstolite::Graph with profiles" do
  let(path) { SpecSupport.tmp_db }
  let(memory) { Graphstolite::Profile.builtin("memory") }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder, profile: memory) }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def created(result : Graphstolite::AddResult) : Graphstolite::Node
    result.as(Graphstolite::Created).node
  end

  def validation_error(&) : Graphstolite::ValidationError
    yield
    raise "expected a ValidationError"
  rescue error : Graphstolite::ValidationError
    error
  end

  def entry_of(id : Int64) : Int64?
    SpecSupport.raw(path) { |db| db.query_one("SELECT entry_id FROM kg_node WHERE id = ?", id, as: Int64?) }
  end

  describe "binding" do
    it "stores the profile and reuses it when reopened without one" do
      graph.close
      Graphstolite::Graph.open(path, SpecSupport.embedder) do |reopened|
        expect(reopened.profile.name).to eq("memory")
      end
    end

    it "uses the open profile for a space without one" do
      expect(graph.space("scratch").profile.name).to eq("open")
    end

    it "binds a different profile per space" do
      research = graph.space("papers", profile: Graphstolite::Profile.builtin("research"))
      expect(research.profile.name).to eq("research")
      expect(graph.profile.name).to eq("memory")
    end

    it "accepts a profile that adds a kind" do
      wider = Graphstolite::Profile.from_yaml(memory.to_yaml.sub("kinds:\n", "kinds:\n  Task: {}\n"))
      expect(graph.space("default", profile: wider).profile.kinds).to have_key("Task")
    end

    it "refuses a profile that removes a kind in use" do
      created(graph.add("Fact", body: "the cache is sqlite"))
      narrower = Graphstolite::Profile.from_yaml("name: memory\nkinds:\n  Memory: {}\n")

      expect { graph.space("default", profile: narrower) }
        .to raise_error(Graphstolite::ValidationError, /cannot remove kind 'Fact'/)
    end

    it "refuses changing the profile on a readonly store" do
      graph.close
      expect do
        Graphstolite::Graph.open(path, SpecSupport.embedder, readonly: true, profile: Graphstolite::Profile.builtin("research"))
      end.to raise_error(Graphstolite::ValidationError, /readonly/)
    end
  end

  describe "strict validation" do
    it "refuses an undeclared kind, listing the valid ones" do
      error = validation_error { graph.add("Task", body: "x") }
      expect(error.hint).to start_with("valid kinds: Memory, Fact, Entity")
    end

    it "refuses an undeclared relation" do
      entity = created(graph.add("Entity", name: "cache"))
      expect do
        graph.add("Memory", body: "x", links: [Graphstolite::Link.new("uses", entity.id)])
      end.to raise_error(Graphstolite::ValidationError, /valid relations: mentions/)
    end

    it "refuses a relation between kinds it does not allow, naming the valid ones" do
      a = created(graph.add("Entity", name: "a"))
      fact = created(graph.add("Fact", body: "b"))
      expect(validation_error { graph.link(a.id, "mentions", fact.id) }.hint)
        .to eq("no relation is allowed from Entity to Fact.")
      expect(validation_error { graph.link(fact.id, "related_to", a.id) }.hint)
        .to eq("valid from Fact to Entity: mentions.")
    end

    it "writes nothing when validation fails" do
      expect { graph.add("Task", body: "x") }.to raise_error(Graphstolite::ValidationError)
      expect(SpecSupport.raw(path) { |db| db.scalar("SELECT COUNT(*) FROM vecsto_entries").as(Int64) }).to eq(0)
    end
  end

  describe "open profile" do
    let(scratch) { graph.space("scratch") }

    it "accepts and records new names" do
      a = created(scratch.add("Idea", body: "a"))
      b = created(scratch.add("Idea", body: "b"))
      scratch.link(a.id, "inspires", b.id)

      vocab = SpecSupport.raw(path) do |db|
        db.query_all("SELECT type, name, uses FROM kg_vocab WHERE space = 'scratch' ORDER BY type", as: {String, String, Int64})
      end
      expect(vocab).to eq([{"kind", "Idea", 2_i64}, {"relation", "inspires", 1_i64}])
    end
  end

  describe "embedding policy" do
    it "gives an embed-none kind no entry" do
      doc = created(graph.add("Document", name: "design.md"))
      expect(entry_of(doc.id)).to be_nil
    end

    it "requires the field a kind embeds" do
      expect { graph.add("Entity", body: "no name") }.to raise_error(Graphstolite::ValidationError, /give a name/)
    end

    it "keeps the entry when updating a kind that embeds its name" do
      entity = created(graph.add("Entity", name: "cache"))
      before = entry_of(entity.id)
      graph.update(entity.id, "notes about the cache")
      expect(entry_of(entity.id)).to eq(before)
    end
  end

  it "does not follow relations the profile holds back" do
    yaml = "name: t\nkinds:\n  A: {}\nrelations:\n  near: {}\n  far: { traverse: false }\n"
    space = graph.space("t", profile: Graphstolite::Profile.from_yaml(yaml))
    a = created(space.add("A", body: "a"))
    b = created(space.add("A", body: "b"))
    c = created(space.add("A", body: "c"))
    space.link(a.id, "near", b.id)
    space.link(a.id, "far", c.id)

    expect(space.expand([a.id]).nodes.map(&.id).sort!).to eq([a.id, b.id].sort!)
    expect(space.expand([a.id], rels: ["far"]).nodes.map(&.id).sort!).to eq([a.id, c.id].sort!)
  end

  it "describes the space" do
    entity = created(graph.add("Entity", name: "cache"))
    created(graph.add("Fact", body: "flush it", links: [Graphstolite::Link.new("mentions", entity.id)]))

    description = graph.describe
    expect(description.profile).to eq("memory")
    expect(description.strict).to be_true
    expect(description.kinds["Fact"]).to eq(1)
    expect(description.kinds["Memory"]).to eq(0)
    expect(description.relations["mentions"]).to eq(1)
    expect(description.guidance).to contain("supersedes")
  end
end
