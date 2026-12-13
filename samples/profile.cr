# Define a profile in YAML and see the hints a strict profile gives on bad input.
require "../src/graphstolite"

path = File.join(Dir.tempdir, "graphstolite-profile.db")
at_exit { File.delete?(path) } # after the graph is closed; Windows cannot delete an open file
embedder = Vecstolite::LexicalEmbedder.new(256)

recipes = Graphstolite::Profile.from_yaml(<<-YAML)
  name: recipes
  kinds:
    Recipe:     { embed: body }
    Ingredient: { embed: name, resolve_by: [name, alias] }
  relations:
    uses: { from: [Recipe], to: [Ingredient] }
  guidance: One Recipe per dish; link each ingredient with `uses`.
  YAML

Graphstolite::Graph.open(path, embedder, profile: recipes) do |graph|
  soup = graph.add("Recipe", body: "Tomato soup with basil",
    links: [Graphstolite::Link.new("uses", "tomato"), Graphstolite::Link.new("uses", "basil")])
    .as(Graphstolite::Created).node
  puts "soup uses: #{graph.expand([soup.id]).nodes.compact_map(&.name).sort!}"

  [
    -> { graph.add("Dish", body: "Bread") },
    -> { graph.add("Recipe", body: "Pesto", links: [Graphstolite::Link.new("contains", "basil")]) },
    -> { graph.link(graph.find("basil", kinds: ["Ingredient"], k: 1).first.node.id, "uses", soup.id) },
  ].each do |attempt|
    attempt.call
  rescue error : Graphstolite::ValidationError
    puts "refused: #{error.hint}"
  end

  puts "describe: #{graph.describe.kinds}"
end
