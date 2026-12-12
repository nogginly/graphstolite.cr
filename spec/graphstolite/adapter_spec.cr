require "../spec_helper"

# The Vecstolite 0.8.0 behaviour Graphstolite relies on (DESIGN.md §2).
Spectator.describe Graphstolite::Adapter do
  let(path) { SpecSupport.tmp_db }
  let(adapter) { Graphstolite::Adapter.open(path, SpecSupport.embedder) }

  after_each do
    adapter.close
    SpecSupport.remove(path)
  end

  def entries : Int64
    adapter.read { |scope| scope.scalar("SELECT COUNT(*) FROM vecsto_entries").as(Int64) }
  end

  it "rolls back an entry when the block raises after a store write" do
    vector = adapter.embed("rolled back")
    expect do
      adapter.transaction do
        adapter.add_entry("rolled back", vector)
        raise "after the store write"
      end
    end.to raise_error(Exception, "after the store write")

    expect(entries).to eq(0)
    adapter.add_entry("kept", adapter.embed("kept"))
    expect(entries).to eq(1)
  end

  it "refuses writes inside a read" do
    expect do
      adapter.read(&.exec("CREATE TABLE nope (x INTEGER)"))
    end.to raise_error(Exception)
  end
end
