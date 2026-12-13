require "json"
require "vecstolite"

require "./graphstolite/error"
require "./graphstolite/records"
require "./graphstolite/profile"
require "./graphstolite/adapter"
require "./graphstolite/schema"
require "./graphstolite/graph"
require "./graphstolite/retrieval"
require "./graphstolite/resolver"
require "./graphstolite/ingest"
require "./graphstolite/maintenance"

# A property graph stored in the same SQLite file as a Vecstolite vector
# store, for agent memory, knowledge and reference content.
#
# Start with `Graph.open`, which returns a handle on one space of the graph.
# A space has a `Profile` that sets its vocabulary. `Graph#add`, `Graph#link`
# and `Graph#ingest` write; `Graph#find` and `Graph#expand` read; `Graph#verify`
# and `Graph#maintain` check the file.
module Graphstolite
  # :nodoc:
  module Version
    VERSION    = {{ `shards version #{__DIR__}`.chomp.stringify }}
    PRERELEASE = VERSION.match(/^\d+\.\d+\.\d+$/).nil?
  end
end
