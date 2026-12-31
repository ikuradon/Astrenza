import NostrKit

@testable import Astrenza

/// A notification centre that keeps what it was handed.
@MainActor
final class FakeAlertCenter: AlertCenter {
  /// What the user answers iOS.
  var allows = true
  /// Whether iOS takes what it is handed.
  var takes = true
  private(set) var cards: [AlertCard] = []

  func permission() async -> AlertPermission { allows ? .given : .refused }
  func askPermission() async -> Bool { allows }

  func show(_ card: AlertCard) async -> Bool {
    if takes { cards.append(card) }
    return takes
  }

  func shown() async -> [ShownAlert] {
    cards.compactMap { card in
      card.target.map { ShownAlert(id: card.id, account: $0.account, date: card.date) }
    }
  }

  func takeAway(_ ids: [String]) { cards.removeAll { ids.contains($0.id) } }
}
