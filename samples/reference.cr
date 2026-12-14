# Ingest a document, cite a chunk, and see the citation flagged when it changes.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-reference.db")
at_exit { File.delete?(path) } # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256)

doc = <<-TEXT
  The cache stores rendered pages.

  Entries expire after one hour.

  The cache is flushed before schema changes.
  TEXT

Graphstolite::Graph.open(path, embedder, profile: Graphstolite::Profile.builtin("memory")) do |graph|
  report = graph.ingest("docs/cache.md", doc, title: "Cache design")
  puts "first ingest: added #{report.added}"

  chunk = graph.find("when do entries expire", kinds: ["Chunk"], k: 1).first.node
  note = graph.add("Fact", body: "Cached pages live for an hour",
    links: [Graphstolite::Link.new("cites", chunk.id)]).as(Graphstolite::Created).node

  report = graph.ingest("docs/cache.md", doc.sub("one hour", "ten minutes"), title: "Cache design")
  puts "re-ingest: kept #{report.kept}, changed #{report.changed}, stale #{report.stale}"
  puts "chunk ##{chunk.id} now reads: #{graph.get(chunk.id).try(&.body)}"
  puts "fact ##{note.id} stale? #{graph.get(note.id).try(&.stale)}"

  graph.update(note.id, "Cached pages live for ten minutes")
  puts "after update, stale? #{graph.get(note.id).try(&.stale)}"
end
