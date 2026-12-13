# Open a graph, add two linked nodes, and find one by meaning.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-quickstart.db")
at_exit { File.delete?(path) }                  # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256) # offline; use a semantic embedder in real use
profile = Graphstolite::Profile.builtin("memory")

Graphstolite::Graph.open(path, embedder, profile: profile) do |graph|
  cache = graph.add("Entity", name: "cache").as(Graphstolite::Created).node
  graph.add("Memory", body: "We use SQLite for the cache because the agent runs offline",
    links: [Graphstolite::Link.new("mentions", cache.id)])

  hit = graph.find("why sqlite for the cache", kinds: ["Memory"], k: 1).first
  puts "found ##{hit.node.id} #{hit.node.kind} (#{hit.reason}): #{hit.node.body}"

  graph.expand([hit.node.id]).edges.each do |edge|
    puts "linked: ##{edge.src} #{edge.rel} ##{edge.dst} (#{graph.get(edge.dst).try(&.name)})"
  end
end
