import AlertCore
import Foundation
import NostrKit

/// The words of a notification. Nothing else of the app is needed for them: whoever shows one outside it says the same.
struct AlertWords: Hashable {
  let title: String
  let body: String

  init(_ notice: AlertNotice) {
    title = notice.isRest ? Self.rest(notice.alerts) : Self.title(notice)
    body = notice.isRest ? "" : Self.body(notice.newest.text)
  }

  private init(title: String, body: String) { (self.title, self.body) = (title, body) }

  static var test: AlertWords {
    AlertWords(
      title: String(localized: "Test notification"), body: String(localized: "This is what a notification looks like."))
  }

  private static func rest(_ alerts: [Alert]) -> String {
    alerts.allSatisfy(\.kind.isInMentions)
      ? String(
        localized: "\(alerts.count) more in Mentions",
        comment: "A notification: more came than are told of one by one")
      : String(
        localized: "\(alerts.count) more",
        comment: "A notification: more came than are told of one by one, posts of chosen people among them")
  }

  private static func title(_ notice: AlertNotice) -> String {
    let (alert, name, others) = (notice.newest, notice.newest.name, notice.others)
    switch alert.kind {
    case .reply: return String(localized: "\(name) replied to you", comment: "A notification")
    case .quote: return String(localized: "\(name) quoted your post", comment: "A notification")
    case .mention: return String(localized: "\(name) mentioned you", comment: "A notification")
    case .repost where others > 0: return String(localized: "\(name) and \(others) others reposted your post")
    case .repost: return String(localized: "\(name) reposted your post")
    case .reaction: return reaction(notice, name, others)
    case .zap: return zap(alert)
    case .post: return String(localized: "\(name) posted", comment: "A notification: somebody the user chose")
    // Whoever sees the screen learns no more than this.
    case .message:
      return String(
        localized: "alerts.newMessage", defaultValue: "New message", comment: "A notification: a direct message came")
    }
  }

  private static func reaction(_ notice: AlertNotice, _ name: String, _ others: Int) -> String {
    if notice.emoji.allSatisfy({ $0 == .heart }) {
      return others > 0
        ? String(localized: "\(name) and \(others) others liked your post")
        : String(localized: "\(name) liked your post")
    }
    // The pictures of two people are the same words.
    let words = notice.emoji.map(sign).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    let signs = words.prefix(3).joined(separator: " ")
    return others > 0
      ? String(localized: "\(name) and \(others) others reacted with \(signs) to your post")
      : String(localized: "\(name) reacted with \(signs) to your post")
  }

  /// No picture is loaded for a custom emoji: its name stands there, as in a text. That of somebody's picture is a key,
  /// which nobody can read.
  private static func sign(_ emoji: ReactionEmoji) -> String {
    if emoji == .heart { return "❤️" }
    if emoji.custom?.person != nil {
      return String(localized: "a person’s picture", comment: "What somebody reacted with, in a sentence or alone")
    }
    return emoji.custom.map { ":\($0.shortcode):" } ?? emoji.content
  }

  private static func zap(_ alert: Alert) -> String {
    let amount = String(localized: "\(alert.satoshis) sats")
    if alert.isForOwnPost { return String(localized: "\(alert.name) zapped your post with \(amount)") }
    return alert.post == nil
      ? String(localized: "\(alert.name) zapped you \(amount)")
      : String(localized: "\(alert.name) zapped you \(amount) for a post")
  }

  private static func body(_ text: AlertText?) -> String {
    switch text {
    case .text(let text)?: text
    case .warning(let reason?)?: String(localized: "Content warning: \(reason)")
    case .warning(nil)?: String(localized: "Content warning")
    case .article?: String(localized: "Quotes an article")
    case nil: ""
    }
  }
}
