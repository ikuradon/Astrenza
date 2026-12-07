/// A NIP-36 content warning: `["content-warning", <optional reason>]`.
public struct ContentWarning: Hashable, Sendable {
  /// Nil when the tag gives no reason or an empty one.
  public var reason: String?

  public init(reason: String? = nil) {
    self.reason = reason
  }
}

extension Event {
  /// The content warning of the first `content-warning` tag, or nil.
  public var contentWarning: ContentWarning? {
    guard let tag = tags.first(where: { $0.name == "content-warning" }) else { return nil }
    return ContentWarning(reason: tag.value.flatMap { $0.isEmpty ? nil : $0 })
  }
}
