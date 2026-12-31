/// What a notification tells of (docs/spec.md, "Notifications").
public enum AlertKind: String, Hashable, Sendable, CaseIterable {
  /// An answer to a post of the account.
  case reply
  /// Everything else that names the account in a text.
  case mention
  case quote
  case zap
  case repost
  case reaction
  /// A direct message: only that there is one is told.
  case message
  /// A new post of somebody the user chose.
  case post

  /// The Mentions tab lists it.
  public var isInMentions: Bool { self != .message && self != .post }

  /// iOS puts it into the list without a sound and without lighting up the screen.
  public var isPassive: Bool { self == .repost || self == .reaction }
}
