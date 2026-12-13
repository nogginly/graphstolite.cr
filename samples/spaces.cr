# Two spaces in one file share ingested content but not each other's nodes.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-spaces.db")
at_exit { File.delete?(path) } # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256)

Graphstolite::Graph.open(path, embedder, space: "curated", profile: Graphstolite::Profile.builtin("memory")) do |curated|
  curated.ingest("docs/auth.md", "Tokens are signed with a rotating key.\n\nSessions last one day.")
  chunk = curated.find("token signing key", kinds: ["Chunk"], k: 1).first.node

  scratch = curated.space("scratch") # no profile given: the permissive "open" profile
  curated.add("Fact", body: "Signing keys rotate", links: [Graphstolite::Link.new("cites", chunk.id)])
  scratch.add("Hunch", body: "Key rotation may break long sessions", links: [Graphstolite::Link.new("about", chunk.id)])

  {curated, scratch}.each do |space|
    hits = space.find("signing key rotation", k: 5)
    puts "#{space.space_name} (#{space.profile.name}): #{hits.map { |hit| "#{hit.node.kind} ##{hit.node.id}" }.join(", ")}"
  end
  puts "spaces: #{curated.spaces}"
end
