require "yaml"

module Graphstolite
  # The vocabulary and policy of one space: which kinds and relations exist,
  # what text each kind embeds, how duplicates are matched, how retrieval
  # scores, and guidance for a model. Loaded from YAML; stored as JSON in
  # `kg_space.profile`.
  #
  # A strict profile refuses undeclared kinds and relations, and relations
  # between kinds it does not list. An open profile (`strict: false`) accepts
  # them and records each new name in `kg_vocab`.
  class Profile
    include JSON::Serializable
    include YAML::Serializable

    # What text of a node becomes its embedding entry.
    enum Embed
      None
      Name
      Body
      NameBody
    end

    class KindSpec
      include JSON::Serializable
      include YAML::Serializable

      getter embed : Embed = Embed::Body
      # Fields `add` compares to find an existing node: `name`, `alias`.
      getter resolve_by : Array(String) = [] of String
      # Similarity at or above which `add` reuses an existing node.
      getter match : Float64 = 0.85
      # Similarity at or above which, below `match`, `add` reports candidates.
      getter ambiguous : Float64 = 0.70
      # Built-in chunker that ingest applies to sources of this kind.
      getter chunker : String? = nil
    end

    class RelationSpec
      include JSON::Serializable
      include YAML::Serializable

      # Allowed source kinds; nil allows any.
      getter from : Array(String)? = nil
      # Allowed target kinds; nil allows any.
      getter to : Array(String)? = nil
      # Whether retrieval follows this relation by default.
      getter? traverse : Bool = true
    end

    class Scoring
      include JSON::Serializable
      include YAML::Serializable

      # Score multiplier per hop away from a similarity match.
      getter hop_decay : Float64 = 0.5

      def initialize
      end
    end

    BUILTIN = {
      "memory"   => {{ read_file("#{__DIR__}/profiles/memory.yml") }},
      "research" => {{ read_file("#{__DIR__}/profiles/research.yml") }},
      "open"     => {{ read_file("#{__DIR__}/profiles/open.yml") }},
    }

    getter name : String
    getter version : Int32 = 1
    getter? strict : Bool = true
    getter kinds : Hash(String, KindSpec) = {} of String => KindSpec
    getter relations : Hash(String, RelationSpec) = {} of String => RelationSpec
    getter scoring : Scoring = Scoring.new
    getter guidance : String = ""

    # A profile shipped with Graphstolite: "memory", "research" or "open".
    def self.builtin(name : String) : Profile
      yaml = BUILTIN[name]? || raise ArgumentError.new("no built-in profile '#{name}'. built-in: #{BUILTIN.keys.join(", ")}")
      from_yaml(yaml)
    end

    def self.load(path : String) : Profile
      from_yaml(File.read(path))
    end

    # Checks that every kind a relation names is declared, when strict.
    def after_initialize
      raise ArgumentError.new("profile name must not be empty") if @name.strip.empty?
      return unless @strict
      @relations.each do |rel, spec|
        {spec.from, spec.to}.each do |list|
          list.try &.each do |kind|
            next if @kinds.has_key?(kind)
            raise ArgumentError.new("profile '#{@name}': relation '#{rel}' names undeclared kind '#{kind}'")
          end
        end
      end
    end

    # Whether retrieval follows *rel* when no relations are named.
    def traverse?(rel : String) : Bool
      @relations[rel]?.try(&.traverse?) != false
    end

    # Relations that retrieval follows only when named.
    def held_back_relations : Array(String)
      @relations.reject { |_, spec| spec.traverse? }.keys
    end

    # Equal profiles store the same text.
    def ==(other : Profile) : Bool
      to_json == other.to_json
    end
  end
end
