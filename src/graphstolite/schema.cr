module Graphstolite
  # :nodoc:
  #
  # Creates and versions the `kg_*` tables in a store's file. The version is
  # kept in `kg_meta`, not in Vecstolite's own metadata.
  module Schema
    VERSION = 1

    DDL = [
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_meta (
          key   TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_space (
          name       TEXT    PRIMARY KEY,
          profile    TEXT,
          created_at INTEGER NOT NULL
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_source (
          id           INTEGER PRIMARY KEY,
          uri          TEXT    NOT NULL UNIQUE,
          content_hash TEXT    NOT NULL,
          ingested_at  INTEGER NOT NULL
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_node (
          id           INTEGER PRIMARY KEY AUTOINCREMENT,
          space        TEXT    REFERENCES kg_space(name),
          kind         TEXT    NOT NULL,
          name         TEXT,
          body         TEXT,
          props        TEXT,
          ukey         TEXT,
          content_hash TEXT,
          entry_id     INTEGER UNIQUE REFERENCES vecsto_entries(id) ON DELETE SET NULL,
          source_id    INTEGER REFERENCES kg_source(id),
          confidence   REAL,
          stale        INTEGER NOT NULL DEFAULT 0,
          valid_from   INTEGER NOT NULL,
          valid_to     INTEGER,
          last_used_at INTEGER,
          UNIQUE (source_id, ukey)
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_alias (
          node_id INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE,
          alias   TEXT    NOT NULL COLLATE NOCASE,
          PRIMARY KEY (alias, node_id)
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_edge (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          space      TEXT    REFERENCES kg_space(name),
          src        INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE,
          rel        TEXT    NOT NULL,
          dst        INTEGER NOT NULL REFERENCES kg_node(id) ON DELETE CASCADE,
          props      TEXT,
          weight     REAL,
          source_id  INTEGER REFERENCES kg_source(id),
          valid_from INTEGER NOT NULL,
          valid_to   INTEGER
        )
        SQL
      <<-SQL,
        CREATE TABLE IF NOT EXISTS kg_vocab (
          space      TEXT    NOT NULL REFERENCES kg_space(name),
          type       TEXT    NOT NULL CHECK (type IN ('kind', 'relation')),
          name       TEXT    NOT NULL,
          first_seen INTEGER NOT NULL,
          uses       INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (space, type, name)
        )
        SQL
      "CREATE INDEX IF NOT EXISTS kg_edge_src ON kg_edge(src, rel)",
      "CREATE INDEX IF NOT EXISTS kg_edge_dst ON kg_edge(dst, rel)",
      "CREATE INDEX IF NOT EXISTS kg_node_kind ON kg_node(space, kind, valid_to)",
      "CREATE INDEX IF NOT EXISTS kg_node_source ON kg_node(source_id)",
    ]

    # Ensures the file's `kg_*` tables are at `VERSION`, creating them if
    # absent. Raises `SchemaError` when the stored version is newer, when it is
    # older (no migrations exist yet), or when tables are missing from a
    # readonly store.
    #
    # Steps:
    # 1. Read the stored version, if any, in a read transaction.
    # 2. Return if it matches; raise if it cannot be used.
    # 3. Otherwise create every table in one write transaction, writing the
    #    version last so a failed setup never records one.
    def self.setup(adapter : Adapter) : Nil
      stored = adapter.read { |scope| stored_version(scope) }
      return if stored == VERSION

      if stored
        raise SchemaError.new("kg schema version #{stored} is newer than this Graphstolite (#{VERSION}).") if stored > VERSION
        raise SchemaError.new("kg schema version #{stored} has no migration to #{VERSION}.")
      end
      raise SchemaError.new("#{adapter.path} has no kg tables and is open readonly.") if adapter.readonly?

      adapter.transaction do |scope|
        DDL.each { |sql| scope.exec sql }
        scope.exec "INSERT INTO kg_meta (key, value) VALUES ('version', ?)", VERSION.to_s
      end
    end

    # The version recorded in `kg_meta`, or nil when the tables do not exist.
    def self.stored_version(scope : Vecstolite::Scope) : Int32?
      present = scope.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'kg_meta'").as(Int64)
      return if present == 0
      scope.query_one?("SELECT value FROM kg_meta WHERE key = 'version'", as: String).try(&.to_i32)
    end
  end
end
