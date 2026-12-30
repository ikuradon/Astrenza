extension Event {
  /// The kinds an end counts for: posts, reposts, reactions and zap receipts. A profile, a list, a deletion or a message
  /// is not lost for a tag of its writer.
  private static let endingKinds: Set<Int> = [1, 6, 7, 16, 9_735]

  /// The second its writer gave it as its end (NIP-40), as the first `expiration` tag has it.
  public var endsAt: Int64? {
    guard Self.endingKinds.contains(kind) else { return nil }
    return tags.first { $0.name == "expiration" }?.value.flatMap { Int64($0) }
  }

  public func hasEnded(at now: Int64) -> Bool { endsAt.map { $0 <= now } ?? false }
}
