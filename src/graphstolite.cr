require "json"
require "vecstolite"

require "./graphstolite/error"
require "./graphstolite/records"
require "./graphstolite/profile"
require "./graphstolite/adapter"
require "./graphstolite/schema"
require "./graphstolite/graph"
require "./graphstolite/retrieval"

module Graphstolite
  # :nodoc:
  module Version
    VERSION    = {{ `shards version #{__DIR__}`.chomp.stringify }}
    PRERELEASE = VERSION.match(/^\d+\.\d+\.\d+$/).nil?
  end
end
