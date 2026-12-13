# Resolve duplicates, link by name, and keep history when a fact changes.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-memory.db")
at_exit { File.delete?(path) } # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256)

Graphstolite::Graph.open(path, embedder, profile: Graphstolite::Profile.builtin("memory")) do |graph|
  # Entities resolve by name, so a second add returns the first node.
  puts "first add:  #{graph.add("Entity", name: "cache").class.name}"
  result = graph.add("Entity", name: "Cache")
  puts "second add: #{result.class.name} ##{result.as(Graphstolite::Matched).node.id}"

  # A link may name its target; "mentions" only targets Entity, so the kind is implied.
  old = graph.add("Memory", body: "The cache runs on Redis",
    links: [Graphstolite::Link.new("mentions", "cache")]).as(Graphstolite::Created).node

  # The fact changed: add the new version and retire the old one, keeping both.
  new = graph.add("Memory", body: "The cache runs on SQLite; Redis was removed", supersedes: old.id,
    links: [Graphstolite::Link.new("mentions", "cache")]).as(Graphstolite::Created).node

  puts "recall: #{graph.find("what does the cache run on", kinds: ["Memory"]).map(&.node.body)}"

  history = graph.expand([new.id], rels: ["supersedes"], include_retired: true)
  history.nodes.each { |node| puts "history: ##{node.id} live=#{node.live?} #{node.body}" }
end
