# Check a graph's integrity, see whether compaction is due, and export it.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-maintenance.db")
at_exit { File.delete?(path) } # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256)

Graphstolite::Graph.open(path, embedder, profile: Graphstolite::Profile.builtin("memory")) do |graph|
  graph.add("Memory", body: "Deploys happen on Tuesdays", links: [Graphstolite::Link.new("mentions", "deploys")])
  draft = graph.add("Fact", body: "Draft note").as(Graphstolite::Created).node
  graph.retire(draft.id)

  violations = graph.verify
  puts violations.empty? ? "verify: no violations" : "verify: #{violations.map(&.rule)}"

  advice = graph.maintain
  puts "maintain: #{advice.live_entries} live, #{advice.tombstones} tombstoned, compact? #{advice.compact_recommended} (#{advice.reason})"

  puts "export:"
  graph.export_markdown(STDOUT)
end
