extension Event {
  /// Its author marked it as protected (NIP-70): only they may hand it to a relay.
  public var isProtected: Bool { tags.contains { $0.name == Self.protectionTag.name } }

  /// `["-"]`.
  public static let protectionTag: Tag = ["-"]
}
