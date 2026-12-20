import NostrKit

// Debug builds only (decision 0002, M2b-6b part 2: the real-data mode of the local gate).
#if DEBUG
  extension HomeReplayTrace {
    /// The spare top inserts a trace holds: one for each attempt after the first of the six a fling step may make
    /// (`InteractionAttempts.maximum` in the gate), so every attempt that counts has a top insert to hold.
    public static let coastInsertCount = 5

    /// The spare top inserts parsed: at most `coastInsertCount`, each a kind 1 note by one of `authors`, once, none of
    /// `held` (every other event of the trace), newer than every event of `held` and than the spare before it. So each
    /// is a top insert whenever it is stored, after any part of the trace, and storing it never meets a stored copy.
    /// Their signatures are verified when the replay opens the trace (`HomeReplayFeed`).
    func checkedCoastInserts(besides held: [Event], authors: Set<PublicKey>) throws(DecodingError) -> [Event] {
      guard coastInserts.count <= Self.coastInsertCount else {
        throw .coastInsert(index: coastInserts.count, "more than \(Self.coastInsertCount) notes")
      }
      let notes = try Self.parse(coastInserts)
      var seen = Set(held.map(\.id))
      var newest = held.map(\.createdAt).max() ?? .min
      for (index, note) in notes.enumerated() {
        guard note.kind == 1 else { throw .coastInsert(index: index, "kind \(note.kind), not a note") }
        guard authors.contains(note.pubkey) else { throw .coastInsert(index: index, "not by a home author") }
        guard seen.insert(note.id).inserted else {
          throw .coastInsert(index: index, "\(note.id.hex.prefix(16)) is held twice")
        }
        guard note.createdAt > newest else {
          throw .coastInsert(index: index, "created at \(note.createdAt), not after \(newest)")
        }
        newest = note.createdAt
      }
      return notes
    }
  }
#endif
