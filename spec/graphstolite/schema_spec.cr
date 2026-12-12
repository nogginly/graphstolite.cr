require "../spec_helper"

Spectator.describe Graphstolite::Schema do
  let(path) { SpecSupport.tmp_db }
  let(embedder) { SpecSupport.embedder }

  after_each { SpecSupport.remove(path) }

  def tables(path : String) : Array(String)
    SpecSupport.raw(path) do |db|
      db.query_all("SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'kg_%' ORDER BY name", as: String)
    end
  end

  it "creates the kg tables and records the version on a fresh file" do
    Graphstolite::Graph.open(path, embedder) do |graph|
      expect(graph.schema_version).to eq(Graphstolite::Schema::VERSION)
    end
    expect(tables(path)).to eq(%w[kg_alias kg_edge kg_meta kg_node kg_source kg_space kg_vocab])
  end

  it "leaves an existing graph untouched when reopened" do
    Graphstolite::Graph.open(path, embedder) { }
    SpecSupport.raw(path) { |db| db.exec "INSERT INTO kg_meta (key, value) VALUES ('marker', 'kept')" }

    Graphstolite::Graph.open(path, embedder) do |graph|
      expect(graph.schema_version).to eq(Graphstolite::Schema::VERSION)
    end
    marker = SpecSupport.raw(path) { |db| db.query_one("SELECT value FROM kg_meta WHERE key = 'marker'", as: String) }
    expect(marker).to eq("kept")
  end

  it "refuses a file written by a newer schema" do
    Graphstolite::Graph.open(path, embedder) { }
    SpecSupport.raw(path) { |db| db.exec "UPDATE kg_meta SET value = '99' WHERE key = 'version'" }

    expect { Graphstolite::Graph.open(path, embedder) }.to raise_error(Graphstolite::SchemaError, /newer/)
  end

  it "refuses an older schema it has no migration for" do
    Graphstolite::Graph.open(path, embedder) { }
    SpecSupport.raw(path) { |db| db.exec "UPDATE kg_meta SET value = '0' WHERE key = 'version'" }

    expect { Graphstolite::Graph.open(path, embedder) }.to raise_error(Graphstolite::SchemaError, /migration/)
  end

  it "refuses a readonly open of a store without kg tables" do
    Vecstolite::Store(JSON::Any, JSON::Any).open(path, embedder) { }

    expect { Graphstolite::Graph.open(path, embedder, readonly: true) }.to raise_error(Graphstolite::SchemaError, /readonly/)
    expect(tables(path)).to be_empty
  end

  it "opens a set-up graph readonly" do
    Graphstolite::Graph.open(path, embedder) { }

    Graphstolite::Graph.open(path, embedder, readonly: true) do |graph|
      expect(graph.readonly?).to be_true
      expect(graph.schema_version).to eq(Graphstolite::Schema::VERSION)
    end
  end

  it "shares the file with Vecstolite's own tables" do
    Graphstolite::Graph.open(path, embedder) { }
    vecsto = SpecSupport.raw(path) do |db|
      db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name LIKE 'vecsto_%'").as(Int64)
    end
    expect(vecsto).to be > 0
  end
end
