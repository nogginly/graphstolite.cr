require "spectator"
require "file_utils"
require "sqlite3"

require "../src/graphstolite"

Spectator.configure do |config|
  config.fail_blank # Fail on no tests.
  config.randomize  # Randomize test order.
end

# Helpers shared by specs.
module SpecSupport
  DIMENSIONS = 64

  def self.embedder : Vecstolite::LexicalEmbedder
    Vecstolite::LexicalEmbedder.new(DIMENSIONS)
  end

  # A path in a fresh temporary directory; the file does not exist yet.
  def self.tmp_db : String
    dir = File.join(Dir.tempdir, "graphstolite-spec-#{Random::Secure.hex(8)}")
    Dir.mkdir_p(dir)
    File.join(dir, "graph.db")
  end

  def self.remove(path : String) : Nil
    FileUtils.rm_rf(File.dirname(path))
  end

  # Runs SQL directly on the file, outside Graphstolite and Vecstolite.
  def self.raw(path : String, &)
    DB.open("sqlite3://#{path}") { |db| yield db }
  end
end
