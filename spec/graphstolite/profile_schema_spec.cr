require "../spec_helper"

# Keeps schemas/profile.schema.json in step with what Profile reads and writes.
# A full JSON Schema validator is not a dependency, so this compares property
# names and the embed enum, not every constraint.
Spectator.describe "schemas/profile.schema.json" do
  let(schema) { JSON.parse(File.read(File.join(__DIR__, "../../schemas/profile.schema.json"))) }

  # A profile that sets every field, so none are omitted when serialised.
  let(full) do
    Graphstolite::Profile.from_yaml(<<-YAML)
      name: full
      version: 2
      strict: true
      kinds:
        A: { embed: name_body, resolve_by: [name, alias], match: 0.9, ambiguous: 0.6 }
      relations:
        r: { from: [A], to: [A], traverse: false }
      scoring: { hop_decay: 0.4 }
      guidance: text
      YAML
  end

  def keys(any : JSON::Any) : Array(String)
    any.as_h.keys.sort!
  end

  def serialised : JSON::Any
    JSON.parse(full.to_json)
  end

  it "lists every top-level field" do
    expect(keys(schema["properties"])).to eq(keys(serialised))
  end

  it "lists every kind field" do
    expect(keys(schema["definitions"]["kind"]["properties"])).to eq(keys(serialised["kinds"]["A"]))
  end

  it "lists every relation field" do
    expect(keys(schema["definitions"]["relation"]["properties"])).to eq(keys(serialised["relations"]["r"]))
  end

  it "lists every scoring field" do
    expect(keys(schema["properties"]["scoring"]["properties"])).to eq(keys(serialised["scoring"]))
  end

  it "lists every embed value" do
    values = Graphstolite::Profile::Embed.values.map { |embed| JSON.parse(embed.to_json).as_s }
    expect(schema["definitions"]["kind"]["properties"]["embed"]["enum"].as_a.map(&.as_s)).to eq(values)
  end

  it "is referenced by every built-in profile" do
    Graphstolite::Profile.builtin_names.each do |name|
      yaml = File.read(File.join(__DIR__, "../../src/graphstolite/profiles/#{name}.yml"))
      expect(yaml.lines.first).to eq("# yaml-language-server: $schema=../../../schemas/profile.schema.json")
    end
  end
end
