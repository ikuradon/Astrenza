import NostrKit

/// One notification: a single thing, reactions to one post or reposts of it, messages, or the rest of many.
public struct AlertNotice: Hashable, Sendable {
  /// The newest first, one at least.
  public let alerts: [Alert]
  /// Only their number is told.
  public let isRest: Bool

  /// Told by themselves at most, for what one look found.
  static let most = 4

  public var newest: Alert { alerts[0] }
  /// People beside the newest one.
  public var others: Int { Set(alerts.map(\.person)).count - 1 }
  public var isPassive: Bool { alerts.allSatisfy(\.kind.isPassive) }
  /// What they reacted with, each once, the last used first.
  public var emoji: [ReactionEmoji] {
    alerts.compactMap(\.emoji).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  /// A single thing, as a push server tells of it.
  public init(_ alert: Alert) { self.init([alert]) }

  private init(_ alerts: [Alert], isRest: Bool = false) {
    self.alerts = alerts.sorted { ($0.at, $0.event) > ($1.at, $1.event) }
    self.isRest = isRest
  }

  /// What is told of these, in the order it is handed to iOS, which lists the last one first.
  public static func notices(of alerts: [Alert]) -> [AlertNotice] {
    struct Group: Hashable {
      let kind: AlertKind
      let post: EventID?
      let single: EventID?
    }
    // They stand apart: nothing is said of them but that they came, and they are never among the rest.
    let messages = alerts.filter { $0.kind == .message }
    let groups = Dictionary(grouping: alerts.filter { $0.kind != .message }) {
      Group(kind: $0.kind, post: $0.post, single: $0.kind.isPassive ? nil : $0.event)
    }
    let newestFirst = groups.values.map { AlertNotice($0) }
      .sorted { ($0.newest.at, $0.newest.event) > ($1.newest.at, $1.newest.event) }
    let rest = newestFirst.dropFirst(most).flatMap(\.alerts)
    return (rest.isEmpty ? [] : [AlertNotice(rest, isRest: true)]) + newestFirst.prefix(most).reversed()
      + (messages.isEmpty ? [] : [AlertNotice(messages)])
  }
}
