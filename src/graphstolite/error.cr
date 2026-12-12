module Graphstolite
  # Base class for errors raised by Graphstolite.
  class Error < Exception; end

  # The file's `kg_*` tables cannot be used: they are newer than this
  # version of Graphstolite, need a migration it does not have, or are missing
  # from a store opened readonly.
  class SchemaError < Error; end

  # An operation named a node that does not exist or is no longer live.
  class NodeNotFound < Error
    getter id : Int64

    def initialize(@id : Int64)
      super("no live node ##{@id}")
    end
  end

  # A write does not fit the space's profile. `hint` lists the valid choices,
  # in a form a model can act on.
  class ValidationError < Error
    getter hint : String

    def initialize(problem : String, @hint : String)
      super(@hint.empty? ? problem : "#{problem} #{@hint}")
    end
  end

  # An operation tried to change shared content from a space, or to link two
  # nodes that a space may not link.
  class OwnershipError < Error; end
end
