import NostrKit

/// What a notification carries beside its words, in its `userInfo`: only what the app needs to find the thing again, no
/// text and no name. The app writes it, and so does the extension that opens what a push server sent (decision 0020).
public struct AlertLink: Hashable, Sendable {
  /// A tab of the app, by the name it has there.
  public enum Tab: String, Hashable, Sendable {
    case home
    case mentions
    case messages
  }

  public let account: PublicKey
  public var tab: Tab
  /// What a tap opens on that tab.
  public var post: EventID?
  /// The one thing it tells of. Nil where it tells of several, as the app's own notification of messages does.
  public var event: EventID?
  /// Once the Mentions tab showed everything up to this second, the notification goes. Nil: reading that tab does not
  /// take it away.
  public var date: Int64?
  /// It tells of what nobody wrote: a reaction, a repost or a zap. Mentions may leave those out, and then it stays.
  public var isActivity = false
  /// Who sent it: a push server, and its name for the registration.
  public var server: String?
  public var registration: String?

  public init(account: PublicKey, tab: Tab = .mentions, post: EventID? = nil) {
    (self.account, self.tab, self.post) = (account, tab, post)
  }

  private enum Key: String { case account, tab, post, event, date, activity, server, registration }

  public init?(_ info: [AnyHashable: Any]) {
    func text(_ key: Key) -> String? { info[key.rawValue] as? String }
    guard let account = text(.account).flatMap(PublicKey.init(hex:)) else { return nil }
    self.init(
      account: account, tab: text(.tab).flatMap(Tab.init) ?? .mentions, post: text(.post).flatMap(EventID.init(hex:)))
    event = text(.event).flatMap(EventID.init(hex:))
    date = info[Key.date.rawValue] as? Int64
    isActivity = info[Key.activity.rawValue] as? Bool == true
    (server, registration) = (text(.server), text(.registration))
  }

  /// As iOS keeps it.
  public var info: [String: Any] {
    let texts: [Key: String?] = [
      .account: account.hex, .tab: tab.rawValue, .post: post?.hex, .event: event?.hex, .server: server,
      .registration: registration,
    ]
    var info: [String: Any] = [:]
    for (key, text) in texts { info[key.rawValue] = text }
    info[Key.date.rawValue] = date
    if isActivity { info[Key.activity.rawValue] = true }
    return info
  }

  /// Both tell of the same thing, or both only that a message came, and a second one of those says nothing more.
  public func takesPlace(of other: AlertLink) -> Bool {
    guard account == other.account else { return false }
    return tab == .messages ? other.tab == .messages : event != nil && event == other.event
  }
}
