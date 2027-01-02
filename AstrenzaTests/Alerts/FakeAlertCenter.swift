import NostrKit

@testable import Astrenza

/// A notification centre that keeps what it was handed.
@MainActor
final class FakeAlertCenter: AlertCenter {
  /// What the user answers iOS, and whether they were asked before.
  var allows = true
  var wasAsked = true
  /// Whether iOS takes what it is handed.
  var takes = true
  private(set) var cards: [AlertCard] = []
  /// What push servers brought.
  var pushes: [ShownAlert] = []

  func permission() async -> AlertPermission { wasAsked ? allows ? .given : .refused : .notAsked }
  func askPermission() async -> Bool {
    wasAsked = true
    return allows
  }

  func show(_ card: AlertCard) async -> Bool {
    if takes { cards.append(card) }
    return takes
  }

  func shown() async -> [ShownAlert] {
    cards.compactMap { card in
      card.target.map {
        ShownAlert(
          id: card.id, target: $0, date: card.date, tellsOfActivity: card.tellsOfActivity, event: card.event)
      }
    } + pushes
  }

  func takeAway(_ ids: [String]) {
    cards.removeAll { ids.contains($0.id) }
    pushes.removeAll { ids.contains($0.id) }
  }
}
