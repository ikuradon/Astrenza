import NostrKit

// Debug builds only (decision 0002, M2b-6b part 2: the real-data mode of the local gate).
#if DEBUG
  extension HomeReplayTrace {
    /// The relaunch's notes a trace holds: more than the window reads above the saved post (the 500 above it and the
    /// newest page of 100) by more than three scan pages (300), so the relaunch shows the scan row with a span to
    /// count, and a tap on its newer end and two on its older end (one under the upper-half exception, one with the row
    /// kept in place) each find posts left, wherever the saved post was.
    public static let relaunchInsertCount = 950

    /// The relaunch's notes parsed: at most `relaunchInsertCount`, each a kind 1 note by one of `authors`, once, none
    /// of `held` (every other event of the trace, the spare top inserts included), newer than every event of `held`
    /// and than the note before it. So all of them are above the saved post whenever they are stored, and storing them
    /// never meets a stored copy. Their signatures are verified when the replay opens the trace (`HomeReplayFeed`).
    func checkedRelaunchInserts(besides held: [Event], authors: Set<PublicKey>) throws(DecodingError) -> [Event] {
      guard relaunchInserts.count <= Self.relaunchInsertCount else {
        throw .relaunchInsert(index: relaunchInserts.count, "more than \(Self.relaunchInsertCount) notes")
      }
      let notes = try Self.parse(relaunchInserts)
      var seen = Set(held.map(\.id))
      var newest = held.map(\.createdAt).max() ?? .min
      for (index, note) in notes.enumerated() {
        guard note.kind == 1 else { throw .relaunchInsert(index: index, "kind \(note.kind), not a note") }
        guard authors.contains(note.pubkey) else { throw .relaunchInsert(index: index, "not by a home author") }
        guard seen.insert(note.id).inserted else {
          throw .relaunchInsert(index: index, "\(note.id.hex.prefix(16)) is held twice")
        }
        guard note.createdAt > newest else {
          throw .relaunchInsert(index: index, "created at \(note.createdAt), not after \(newest)")
        }
        newest = note.createdAt
      }
      return notes
    }
  }
#endif
