require "../spec_helper"

Spectator.describe "Graphstolite::Graph spaces" do
  let(path) { SpecSupport.tmp_db }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder) }
  let(curated) { graph.space("curated") }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def created(result : Graphstolite::AddResult) : Graphstolite::Node
    result.as(Graphstolite::Created).node
  end

  # Shared content is written by the content layer (ingest), which does not
  # exist yet, so these specs insert a content node directly.
  def content_node : Int64
    graph # creates the kg tables first
    SpecSupport.raw(path) do |db|
      db.exec("INSERT INTO kg_node (space, kind, name, body, valid_from) VALUES (NULL, 'Chunk', 'doc#0', 'shared text', 0)")
        .last_insert_id
    end
  end

  it "uses the default space when none is named" do
    expect(graph.space_name).to eq("default")
    node = created(graph.add("Fact", body: "x"))
    expect(node.space).to eq("default")
    expect(graph.spaces).to eq(["default"])
  end

  it "records each space on first write" do
    created(graph.add("Fact", body: "a"))
    created(curated.add("Fact", body: "b"))
    expect(graph.spaces).to eq(%w[curated default])
  end

  it "refuses an empty or padded space name" do
    expect { graph.space("") }.to raise_error(ArgumentError)
    expect { graph.space(" x") }.to raise_error(ArgumentError)
  end

  it "hides another space's nodes and edges" do
    a = created(graph.add("Entity", name: "a"))
    b = created(graph.add("Entity", name: "b"))
    graph.link(a.id, "related_to", b.id)

    expect(curated.get(a.id)).to be_nil
    expect(curated.edges(a.id)).to be_empty
  end

  it "reports another space's node as not found" do
    other = created(curated.add("Fact", body: "curated only"))

    expect { graph.retire(other.id) }.to raise_error(Graphstolite::NodeNotFound)
    expect { graph.update(other.id, "x") }.to raise_error(Graphstolite::NodeNotFound)
    expect { graph.add("Fact", body: "y", links: [Graphstolite::Link.new("cites", other.id)]) }
      .to raise_error(Graphstolite::NodeNotFound)
  end

  it "refuses an edge between spaces" do
    mine = created(graph.add("Fact", body: "mine"))
    theirs = created(curated.add("Fact", body: "theirs"))

    expect { graph.link(mine.id, "cites", theirs.id) }.to raise_error(Graphstolite::NodeNotFound)
  end

  it "lets every space see and link shared content" do
    chunk = content_node
    a = created(graph.add("Memory", body: "from default", links: [Graphstolite::Link.new("cites", chunk)]))
    b = created(curated.add("Fact", body: "from curated", links: [Graphstolite::Link.new("cites", chunk)]))

    expect(graph.get(chunk).try(&.content?)).to be_true
    expect(curated.get(chunk).try(&.content?)).to be_true
    expect(graph.edges(chunk).map(&.src)).to eq([a.id])
    expect(curated.edges(chunk).map(&.src)).to eq([b.id])
  end

  it "refuses to change shared content from a space" do
    chunk = content_node

    expect { graph.update(chunk, "edited") }.to raise_error(Graphstolite::OwnershipError)
    expect { graph.retire(chunk) }.to raise_error(Graphstolite::OwnershipError)
  end

  it "refuses a space edge between two shared content nodes" do
    first = content_node
    second = content_node

    expect { graph.link(first, "next", second) }.to raise_error(Graphstolite::OwnershipError)
  end

  it "retiring a space node leaves another space's edges to shared content" do
    chunk = content_node
    mine = created(graph.add("Memory", body: "mine", links: [Graphstolite::Link.new("cites", chunk)]))
    created(curated.add("Fact", body: "theirs", links: [Graphstolite::Link.new("cites", chunk)]))

    graph.retire(mine.id)
    expect(curated.edges(chunk).size).to eq(1)
  end

  it "opens a named space directly" do
    Graphstolite::Graph.open(path, SpecSupport.embedder, space: "curated") do |direct|
      expect(direct.space_name).to eq("curated")
    end
  end
end
