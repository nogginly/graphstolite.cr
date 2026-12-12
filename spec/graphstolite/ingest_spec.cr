require "../spec_helper"

Spectator.describe "Graphstolite::Graph#ingest" do
  let(path) { SpecSupport.tmp_db }
  let(graph) { Graphstolite::Graph.open(path, SpecSupport.embedder, profile: Graphstolite::Profile.builtin("memory")) }
  let(uri) { "docs/cache.md" }
  let(text) { "Alpha cache design.\n\nBravo sqlite storage.\n\nCharlie flush policy." }

  after_each do
    graph.close
    SpecSupport.remove(path)
  end

  def scalar(sql : String, *args) : Int64
    SpecSupport.raw(path) { |db| db.scalar(sql, *args).as(Int64) }
  end

  # Live chunk ids of *uri*, in order.
  def chunk_ids : Array(Int64)
    SpecSupport.raw(path) do |db|
      db.query_all("SELECT n.id FROM kg_node n JOIN kg_source s ON s.id = n.source_id " \
                   "WHERE s.uri = ? AND n.kind = 'Chunk' AND n.valid_to IS NULL ORDER BY CAST(n.ukey AS INTEGER)",
        uri, as: Int64)
    end
  end

  def bodies : Array(String)
    chunk_ids.map { |id| graph.get(id).as(Graphstolite::Node).body.as(String) }
  end

  def live_rel(rel : String) : Int64
    scalar("SELECT COUNT(*) FROM kg_edge WHERE rel = ? AND valid_to IS NULL", rel)
  end

  def cite(chunk : Int64, on : Graphstolite::Graph? = nil) : Int64
    (on || graph).add("Memory", body: "note on #{chunk}", links: [Graphstolite::Link.new("cites", chunk)])
      .as(Graphstolite::Created).node.id
  end

  it "creates a document and linked chunks in shared content" do
    report = graph.ingest(uri, text, title: "Cache design")

    expect({report.added, report.kept, report.changed, report.removed}).to eq({3, 0, 0, 0})
    expect(bodies).to eq(["Alpha cache design.", "Bravo sqlite storage.", "Charlie flush policy."])
    document = graph.get(report.document.as(Int64)).as(Graphstolite::Node)
    expect({document.kind, document.name, document.content?}).to eq({"Document", "Cache design", true})
    expect(live_rel("part_of")).to eq(3)
    expect(live_rel("next")).to eq(2)
    expect(scalar("SELECT COUNT(*) FROM vecsto_entries WHERE deleted = 0")).to eq(3)
  end

  it "does nothing when the content is unchanged" do
    graph.ingest(uri, text)
    report = graph.ingest(uri, text)

    expect(report.unchanged).to be_true
    expect(report.kept).to eq(3)
    expect(scalar("SELECT COUNT(*) FROM vecsto_entries")).to eq(3)
  end

  it "keeps the ids of unchanged chunks and of a chunk edited in place" do
    graph.ingest(uri, text)
    before = chunk_ids
    report = graph.ingest(uri, text.sub("Bravo sqlite storage.", "Bravo sqlite storage, rewritten."))

    expect({report.kept, report.changed, report.added, report.removed}).to eq({2, 1, 0, 0})
    expect(chunk_ids).to eq(before)
    expect(bodies[1]).to eq("Bravo sqlite storage, rewritten.")
    expect(scalar("SELECT COUNT(*) FROM vecsto_entries WHERE deleted = 1")).to eq(1)
  end

  it "keeps ids when a chunk is inserted, and rebuilds the chain" do
    graph.ingest(uri, text)
    before = chunk_ids
    report = graph.ingest(uri, text.sub("Bravo", "Inserted paragraph.\n\nBravo"))

    expect({report.kept, report.added}).to eq({3, 1})
    after = chunk_ids
    expect([after[0], after[2], after[3]]).to eq(before)
    expect(live_rel("next")).to eq(3)
  end

  it "keeps ids when chunks move" do
    graph.ingest(uri, text)
    before = chunk_ids
    graph.ingest(uri, "Charlie flush policy.\n\nAlpha cache design.\n\nBravo sqlite storage.")

    expect(chunk_ids).to eq([before[2], before[0], before[1]])
  end

  it "retires a removed chunk and flags nodes that cite it, in every space" do
    graph.ingest(uri, text)
    removed = chunk_ids[1]
    mine = cite(removed)
    theirs = cite(removed, on: graph.space("curated", profile: Graphstolite::Profile.builtin("memory")))

    report = graph.ingest(uri, text.sub("\n\nBravo sqlite storage.", ""))

    expect({report.removed, report.stale}).to eq({1, 2})
    expect(graph.get(removed).as(Graphstolite::Node).live?).to be_false
    expect(graph.get(mine).as(Graphstolite::Node).stale).to be_true
    expect(graph.space("curated").get(theirs).as(Graphstolite::Node).stale).to be_true
    expect(graph.edges(removed)).to be_empty
  end

  it "flags nodes citing a chunk that changed, and keeps their citation" do
    graph.ingest(uri, text)
    chunk = chunk_ids[0]
    note = cite(chunk)

    report = graph.ingest(uri, text.sub("Alpha cache design.", "Alpha cache redesign."))

    expect(report.stale).to eq(1)
    expect(graph.get(note).as(Graphstolite::Node).stale).to be_true
    expect(graph.edges(note).map(&.dst)).to eq([chunk])
  end

  it "clears the stale flag when the citing node is updated" do
    graph.ingest(uri, text)
    note = cite(chunk_ids[0])
    graph.ingest(uri, text.sub("Alpha", "Alpha changed"))

    expect(graph.update(note, "rechecked").stale).to be_false
  end

  it "makes chunks findable from every space" do
    graph.ingest(uri, text)
    other = graph.space("other")

    expect(other.find("sqlite storage", k: 1).first.node.body).to eq("Bravo sqlite storage.")
    expect(graph.find("sqlite storage", k: 1).first.node.content?).to be_true
  end

  it "accepts pre-split chunks" do
    report = graph.ingest("notes", ["one", "two"])
    expect(report.added).to eq(2)
  end

  it "accepts any indexable collection of chunks, in order" do
    graph.ingest(uri, Deque{"one", "two"})
    expect(bodies).to eq(%w[one two])

    report = graph.ingest(uri, {"one", "two"})
    expect(report.unchanged).to be_true
  end

  it "splits plain text at blank lines, ignoring extra whitespace" do
    graph.ingest(uri, "  one  \n\n\n two \n \nthree")
    expect(bodies).to eq(%w[one two three])
  end

  it "refuses to ingest on a readonly graph" do
    graph.ingest(uri, text)
    graph.close
    Graphstolite::Graph.open(path, SpecSupport.embedder, readonly: true) do |readonly|
      expect { readonly.ingest(uri, "changed") }.to raise_error(Exception)
    end
  end

  it "still lets spaces not change shared chunks" do
    graph.ingest(uri, text)
    expect { graph.retire(chunk_ids[0]) }.to raise_error(Graphstolite::OwnershipError)
  end
end
