/// How newer posts reach a timeline: the `updates` field of its definition (decision 0005, section 3).
public enum TimelineUpdates: Hashable, Sendable, Codable {
  /// A live stream fills it (Home): a post newer than every shown post is a top insert, and the gap rows on screen
  /// are told to the stream's automatic backfill.
  case live
  /// Query pages fill it (a profile): a post newer than every shown post waits under R11, and the list ends with the
  /// row that asks for the next older page.
  case bounded
}
