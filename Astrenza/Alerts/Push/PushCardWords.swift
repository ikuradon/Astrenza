import AlertCore
import Foundation
import NostrKit
import PushCore
import UserNotifications

// Built into the notification extension, too: it shows what a push says, and the app says the same with the same words.

extension AlertWords {
  init(_ words: PushCard.Words) {
    switch words {
    // It names nobody, and says nothing of a mute that may not be there.
    case .something, .unsure:
      self.init(
        title: String(
          localized: "New notification",
          comment: "A notification of which nothing more is known. Push servers name this key to iOS: never change it"))
    case .news(let notice): self.init(notice)
    case .muted:
      self.init(
        title: String(
          localized: "Something from a person you muted",
          comment: "A notification from a push server that does not know whom the user muted"))
    case .more(let count): self.init(title: Self.more(count))
    case .test: self = .test
    case .activation:
      self.init(
        title: String(localized: "Almost done", comment: "A notification: a push server waits for the app's answer"),
        body: String(
          localized: "Open Astrenza to finish turning on notifications.",
          comment: "A notification: a push server waits for the app's answer"))
    case .ending(let server):
      self.init(
        title: String(
          localized: "Notifications stop soon", comment: "A notification: a registration at a push server ends"),
        body: String(
          localized: "Open Astrenza so that \(server) goes on sending them.",
          comment: "A notification: a registration at a push server ends. The name of the server"))
    }
  }
}

extension UNMutableNotificationContent {
  /// Shows the push as `card` has it. Nothing of what the server sent stays in it but the card's link.
  func show(_ card: PushCard) {
    let words = AlertWords(card.words)
    (title, subtitle, body) = (words.title, card.owner ?? "", words.body)
    threadIdentifier = card.link?.account.hex ?? ""
    userInfo = card.link?.info ?? [:]
    interruptionLevel = card.isPassive ? .passive : .active
    sound = card.hasSound ? .default : nil
  }
}
