module Graphstolite
  # Base class for errors raised by Graphstolite.
  class Error < Exception; end

  # The file's `kg_*` tables cannot be used: they are newer than this
  # version of Graphstolite, need a migration it does not have, or are missing
  # from a store opened readonly.
  class SchemaError < Error; end
end
