require "digest/sha256"

module Graphstolite
  class Graph
    DOCUMENT_KIND = "Document"
    CHUNK_KIND    = "Chunk"

    # A stored chunk of a source, in order.
    private record StoredChunk, id : Int64, hash : String, entry_id : Int64?, position : Int32

    # Ingest's decision for one new chunk: keep, change or add.
    private record ChunkPlan, text : String, hash : String, old : StoredChunk?, changed : Bool

    # Ingests *content* from *uri*, split into paragraphs at blank lines. A
    # convenience for plain text; see `ingest(uri, chunks)`.
    def ingest(uri : String, content : String, title : String? = nil) : IngestReport
      ingest(uri, content.split(/\n\s*\n/).map(&.strip).reject(&.empty?), title)
    end

    # Ingests *chunks*, in order, from *uri* into shared content: one Document
    # node and one Chunk node per chunk, linked by `part_of` and `next`, with `space`
    # nil so every space sees them.
    #
    # The caller splits the content and is responsible for choosing a split
    # that suits it. Re-ingest pairs chunks by text, so boundaries should follow
    # the content's structure (headings, functions, pages), not its size: with
    # fixed-size windows, a one-word edit shifts every later boundary, and every
    # later chunk, and every citation of it, looks changed.
    #
    # *chunks* is any ordered, sized collection (`Array`, `Deque`, `Slice`,
    # `StaticArray`, a tuple); anything but an `Array` is copied into one.
    # Ingest needs every chunk before it writes, so a lazy source is collected
    # first, by the caller, with `to_a`.
    #
    # Re-ingesting compares with what is stored:
    # - The same content is a no-op.
    # - A chunk whose text is unchanged keeps its node, entry and edges, even
    #   if it moved.
    # - A chunk whose text changed in place keeps its node id and gets a new
    #   entry. Nodes in any space linking to it are flagged stale.
    # - A chunk that is gone is retired with its edges. Nodes in any space
    #   linking to it are flagged stale.
    #
    # Only new and changed texts are embedded, before the write transaction.
    def ingest(uri : String, chunks : Indexable(String), title : String? = nil) : IngestReport
      check_word(uri, "uri")
      chunks = chunks.to_a
      digest = Digest::SHA256.hexdigest(chunks.join("\u{1E}"))
      stored_hash, old = @adapter.read { |scope| {source_hash(scope, uri), stored_chunks(scope, uri)} }
      return IngestReport.new(uri, document_id(uri), true, old.size, 0, 0, 0, 0) if stored_hash == digest

      plans = plan_chunks(chunks, old)
      fresh = plans.select { |plan| plan.old.nil? || plan.changed }
      vectors = fresh.zip(@adapter.embed_all(fresh.map(&.text))).to_h { |(plan, vector)| {plan.text, vector} }
      kept_ids = plans.compact_map(&.old.try(&.id)).to_set
      gone = old.reject { |chunk| kept_ids.includes?(chunk.id) }

      document = 0_i64
      stale = 0
      @adapter.transaction do |scope|
        now = Time.utc.to_unix
        source_id = record_source(scope, uri, digest, now)
        document = document_node(scope, source_id, title || uri, now)
        gone.each { |chunk| stale += flag_citers(scope, chunk.id); retire_chunk(scope, chunk, now) }
        ids = plans.map_with_index do |plan, position|
          write_chunk(scope, plan, position, vectors[plan.text]?, source_id, document, now).tap do |id|
            stale += flag_citers(scope, id) if plan.changed
          end
        end
        relink_chain(scope, ids, source_id, now)
      end

      IngestReport.new(uri, document, false,
        kept: plans.count { |plan| plan.old && !plan.changed }, changed: plans.count(&.changed),
        added: plans.count(&.old.nil?), removed: gone.size, stale: stale)
    end

    # Pairs each new chunk with a stored one.
    #
    # Steps:
    # 1. Same text: pair by hash, each stored chunk used once, in order.
    # 2. Changed in place: between two consecutive pairs from step 1, pair the
    #    remaining new and stored chunks in order.
    # 3. Unpaired new chunks are added; unpaired stored chunks are gone.
    private def plan_chunks(chunks : Array(String), old : Array(StoredChunk)) : Array(ChunkPlan)
      hashes = chunks.map { |text| Digest::SHA256.hexdigest(text) }
      by_hash = old.group_by(&.hash)
      paired = hashes.map { |hash| by_hash[hash]?.try(&.shift?) }
      changed = Array(StoredChunk?).new(chunks.size, nil)

      used = paired.compact.map(&.id).to_set
      last_anchor = -1
      waiting = [] of Int32
      (0..chunks.size).each do |index|
        anchor = index == chunks.size ? old.size : paired[index].try { |chunk| old.index!(chunk) }
        if anchor.nil?
          waiting << index
          next
        end
        if anchor > last_anchor
          free = old[(last_anchor + 1)...anchor].reject { |chunk| used.includes?(chunk.id) }
          waiting.zip?(free).each do |(new_index, chunk)|
            next unless chunk
            changed[new_index] = chunk
            used << chunk.id
          end
          last_anchor = anchor
        end
        waiting.clear
      end

      chunks.map_with_index do |text, index|
        if same = paired[index]
          ChunkPlan.new(text, hashes[index], same, false)
        elsif edited = changed[index]
          ChunkPlan.new(text, hashes[index], edited, true)
        else
          ChunkPlan.new(text, hashes[index], nil, false)
        end
      end
    end

    private def source_hash(scope : Vecstolite::Scope, uri : String) : String?
      scope.query_one?("SELECT content_hash FROM kg_source WHERE uri = ?", uri, as: String)
    end

    private def stored_chunks(scope : Vecstolite::Scope, uri : String) : Array(StoredChunk)
      list = [] of StoredChunk
      scope.query("SELECT n.id, n.content_hash, n.entry_id, n.ukey FROM kg_node n " \
                  "JOIN kg_source s ON s.id = n.source_id " \
                  "WHERE s.uri = ? AND n.space IS NULL AND n.kind = ? AND n.valid_to IS NULL", uri, CHUNK_KIND) do |rows|
        rows.each do
          list << StoredChunk.new(rows.read(Int64), rows.read(String), rows.read(Int64?), rows.read(String).to_i)
        end
      end
      list.sort_by!(&.position)
    end

    private def document_id(uri : String) : Int64?
      @adapter.read do |scope|
        scope.query_one?("SELECT n.id FROM kg_node n JOIN kg_source s ON s.id = n.source_id " \
                         "WHERE s.uri = ? AND n.space IS NULL AND n.ukey = 'document'", uri, as: Int64)
      end
    end

    private def record_source(scope : Vecstolite::Scope, uri : String, digest : String, now : Int64) : Int64
      scope.exec "INSERT INTO kg_source (uri, content_hash, ingested_at) VALUES (?, ?, ?) " \
                 "ON CONFLICT(uri) DO UPDATE SET content_hash = excluded.content_hash, " \
                 "ingested_at = excluded.ingested_at", uri, digest, now
      scope.query_one("SELECT id FROM kg_source WHERE uri = ?", uri, as: Int64)
    end

    private def document_node(scope : Vecstolite::Scope, source_id : Int64, title : String, now : Int64) : Int64
      existing = scope.query_one?("SELECT id FROM kg_node WHERE source_id = ? AND space IS NULL " \
                                  "AND ukey = 'document'", source_id, as: Int64)
      if existing
        scope.exec "UPDATE kg_node SET name = ? WHERE id = ?", title, existing
        return existing
      end
      scope.exec("INSERT INTO kg_node (space, kind, name, ukey, source_id, valid_from) " \
                 "VALUES (NULL, ?, ?, 'document', ?, ?)", DOCUMENT_KIND, title, source_id, now).last_insert_id
    end

    # Writes one planned chunk and returns its node id. Kept chunks are only
    # given a temporary key until `relink_chain` sets positions; changed
    # chunks get a new entry; new chunks are created with a `part_of` edge to
    # the document.
    private def write_chunk(scope : Vecstolite::Scope, plan : ChunkPlan, position : Int32,
                            vector : Vecstolite::Embedding?, source_id : Int64, document : Int64, now : Int64) : Int64
      if old = plan.old
        scope.exec "UPDATE kg_node SET ukey = ? WHERE id = ?", "moving:#{old.id}", old.id
        if plan.changed && vector
          entry_id = @adapter.add_entry(plan.text, vector)
          scope.exec "UPDATE kg_node SET body = ?, content_hash = ?, entry_id = ? WHERE id = ?",
            plan.text, plan.hash, entry_id, old.id
          old.entry_id.try { |entry| @adapter.delete_entry(entry) }
        end
        return old.id
      end
      entry_id = vector ? @adapter.add_entry(plan.text, vector) : nil
      id = scope.exec("INSERT INTO kg_node (space, kind, body, content_hash, ukey, entry_id, source_id, valid_from) " \
                      "VALUES (NULL, ?, ?, ?, ?, ?, ?, ?)",
        CHUNK_KIND, plan.text, plan.hash, "new:#{plan.hash}:#{position}", entry_id, source_id, now).last_insert_id
      content_edge(scope, id, "part_of", document, source_id, now)
      id
    end

    # Flags live nodes of any space that link to *chunk*; returns how many
    # were newly flagged.
    private def flag_citers(scope : Vecstolite::Scope, chunk : Int64) : Int32
      scope.exec("UPDATE kg_node SET stale = 1 WHERE stale = 0 AND valid_to IS NULL AND space IS NOT NULL " \
                 "AND id IN (SELECT src FROM kg_edge WHERE dst = ? AND valid_to IS NULL)", chunk).rows_affected.to_i32
    end

    private def retire_chunk(scope : Vecstolite::Scope, chunk : StoredChunk, now : Int64) : Nil
      scope.exec "UPDATE kg_edge SET valid_to = ? WHERE (src = ? OR dst = ?) AND valid_to IS NULL", now, chunk.id, chunk.id
      scope.exec "UPDATE kg_node SET valid_to = ?, entry_id = NULL, ukey = NULL WHERE id = ?", now, chunk.id
      chunk.entry_id.try { |entry| @adapter.delete_entry(entry) }
    end

    # Sets each chunk's position and rebuilds the `next` chain in order.
    private def relink_chain(scope : Vecstolite::Scope, ids : Array(Int64), source_id : Int64, now : Int64) : Nil
      ids.each_with_index { |id, position| scope.exec "UPDATE kg_node SET ukey = ? WHERE id = ?", position.to_s, id }
      scope.exec "UPDATE kg_edge SET valid_to = ? WHERE rel = 'next' AND space IS NULL AND valid_to IS NULL " \
                 "AND source_id = ?", now, source_id
      ids.each_cons_pair { |before, after| content_edge(scope, before, "next", after, source_id, now) }
    end

    private def content_edge(scope : Vecstolite::Scope, src : Int64, rel : String, dst : Int64,
                             source_id : Int64, now : Int64) : Nil
      scope.exec "INSERT INTO kg_edge (space, src, rel, dst, source_id, valid_from) VALUES (NULL, ?, ?, ?, ?, ?)",
        src, rel, dst, source_id, now
    end
  end
end
