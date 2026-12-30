extension Event {
  /// The kinds an end counts for: posts of any kind, reposts, reactions and zap receipts. A profile, a list, a deletion
  /// or a message is not lost for a tag of its writer.
  private static let endingKinds = Set(PostKinds.named + [7, 9_735])

  /// The second its writer gave it as its end (NIP-40), as the first `expiration` tag has it.
  public var endsAt: Int64? {
    guard Self.endingKinds.contains(kind) else { return nil }
    return tags.first { $0.name == "expiration" }?.value.flatMap { Int64($0) }
  }

  public func hasEnded(at now: Int64) -> Bool { endsAt.map { $0 <= now } ?? false }
}
