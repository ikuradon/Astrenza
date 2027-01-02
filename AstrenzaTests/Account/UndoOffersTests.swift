import NostrKit
import NostrTestSupport
import Testing
import TimelineSources

@testable import Astrenza

/// "Undo" after a mute was lifted or somebody was taken off a list (docs/spec.md, "Letters, colours and sheets").
@MainActor @Suite(.hangCap)
struct UndoOffersTests {
  private static func offer(_ undo: @escaping @MainActor () -> Void = {}) -> UndoOffers.Offer {
    UndoOffers.Offer(place: .lists, words: "Ann is no longer on “Friends”", stands: { true }, undo: undo)
  }

  @Test func anOfferGoesByItselfAndDoesNothingThen() async {
    let offers = UndoOffers(time: .milliseconds(50), hasVoiceOver: { false })
    var undone = 0
    let offer = Self.offer { undone += 1 }
    offers.make(offer)
    #expect(offers.offer(on: .lists) != nil)
    await eventually { offers.offer(on: .lists) == nil }
    await offers.take(offer)
    #expect(undone == 0)
  }

  /// Whoever has to find the button with VoiceOver is given the time.
  @Test func withVoiceOverAnOfferStays() async throws {
    let offers = UndoOffers(time: .milliseconds(20), hasVoiceOver: { true })
    offers.make(Self.offer())
    try await Task.sleep(for: .milliseconds(200))
    #expect(offers.offer(on: .lists) != nil)
  }
}
