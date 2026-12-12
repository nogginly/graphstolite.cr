require "./spec_helper"

Spectator.describe Graphstolite do
  it "reports the version from shard.yml" do
    expect(Graphstolite::Version::VERSION).to match(/^\d+\.\d+\.\d+/)
  end

  it "links against Vecstolite" do
    store_dims = Vecstolite::LexicalEmbedder.new(8).dimensions
    expect(store_dims).to eq(8)
  end
end
