import Accessibility
import AstrenzaDesign
import HomeTimeline
import NostrKit
import Observation
import SwiftUI
import TimelineSources
import UIKit

/// The way back for some seconds after a mute was lifted or somebody was taken off a list (docs/spec.md, "Letters,
/// colours and sheets"). One at a time. What was done is done already: without a tap nothing more happens.
@MainActor @Observable
final class UndoOffers {
  /// The banner stands on the screens where such a change is made.
  enum Place { case mutes, lists }

  struct Offer: Identifiable {
    let id = UUID()
    let place: Place
    /// What was done.
    let words: String
    /// Nothing else was changed since.
    let stands: @MainActor () -> Bool
    let undo: @MainActor () async -> Void
  }

  private var last: Offer?
  @ObservationIgnored private var ending: Task<Void, Never>?
  @ObservationIgnored private let time: Duration
  @ObservationIgnored private let hasVoiceOver: () -> Bool

  init(
    time: Duration = .seconds(6), hasVoiceOver: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning }
  ) {
    (self.time, self.hasVoiceOver) = (time, hasVoiceOver)
  }

  func offer(on place: Place) -> Offer? { last.flatMap { $0.place == place && $0.stands() ? $0 : nil } }

  func make(_ offer: Offer) {
    end()
    last = offer
    // Whoever has to find the button with VoiceOver is given no time (`UndoOffer`).
    guard !hasVoiceOver() else { return }
    ending = Task { [weak self, time] in
      try? await Task.sleep(for: time)
      if !Task.isCancelled { self?.end() }
    }
  }

  func end() {
    ending?.cancel()
    (last, ending) = (nil, nil)
  }

  /// Once: a second tap finds nothing.
  func take(_ offer: Offer) async {
    guard last?.id == offer.id else { return }
    end()
    await offer.undo()
  }
}

/// The banner over the bottom of a screen. With VoiceOver on, it is where the next touch begins, and goes once that has
/// left it.
struct UndoOffer: View {
  let offers: UndoOffers
  let offer: UndoOffers.Offer
  @AccessibilityFocusState private var isFocused: Bool
  @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver

  var body: some View {
    UndoBanner(Text(verbatim: offer.words), button: Text("Undo", comment: "Takes back what was just done")) {
      Task { await offers.take(offer) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityFocused($isFocused)
    .accessibilityAction(.escape) { offers.end() }
    .accessibilityIdentifier("undo.banner")
    .task {
      guard hasVoiceOver else { return }
      AccessibilityNotification.Announcement(offer.words).post()
      // The row that went had the focus: VoiceOver finds it another one first.
      try? await Task.sleep(for: .seconds(1))
      isFocused = true
    }
    .onChange(of: isFocused) { wasFocused, isFocused in if wasFocused, !isFocused { offers.end() } }
    .id(offer.id)
  }
}

extension AccountWriter {
  /// Ends a mute made on this device. `name`: what was muted.
  func lift(_ item: MuteItem, named name: String) {
    if let lifted = mutes.remove(item) { offerBack(lifted, name) }
  }

  /// "Unmute" in somebody's menu.
  func unmute(_ person: PublicKey, name: String) {
    if let lifted = mutes.unmute(person, name: name) { offerBack(lifted, name) }
  }

  private func offerBack(_ lifted: LiftedMute, _ name: String) {
    let (mutes, without) = (mutes, mutes.items)
    undo.make(
      UndoOffers.Offer(
        place: .mutes, words: String(localized: "\(name) is no longer muted"), stands: { mutes.items == without },
        undo: { mutes.putBack(lifted) }))
  }
}
