require "../spec_helper"

Spectator.describe Graphstolite::Graph do
  let(path) { SpecSupport.tmp_db }
  let(embedder) { SpecSupport.embedder }

  after_each { SpecSupport.remove(path) }

  it "closes the graph when the block returns" do
    graph = Graphstolite::Graph.open(path, embedder) { |opened| opened }
    expect(graph.closed?).to be_true
  end

  it "closes the graph when the block raises" do
    captured = nil.as(Graphstolite::Graph?)
    expect do
      Graphstolite::Graph.open(path, embedder) do |graph|
        captured = graph
        raise "boom"
      end
    end.to raise_error(Exception, "boom")
    expect(captured.try(&.closed?)).to be_true
  end

  it "allows close to be called twice" do
    graph = Graphstolite::Graph.open(path, embedder)
    graph.close
    expect { graph.close }.not_to raise_error
  end
end
