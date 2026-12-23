import Dispatch
import HomeTimeline
import NostrKit
import StoreCore
import TimelineRows

/// A person's pinned posts as the store has them.
public struct ProfilePins: Sendable {
  public static let none = ProfilePins(
    page: HomeStorePage(events: [], context: [], cut: false), order: [], missing: [:])
  /// The newest, which stands above the profile's posts, and as many others behind it: a list can name any number.
  static let limit = 21

  /// Those that can be shown, the newest pin first, with what showing them needs.
  public var page: HomeStorePage
  /// Those and the muted ones.
  public var order: [EventID]
  /// Those the store does not hold, with where they may be found.
  public var missing: [EventID: NoteHints]
}

extension ProfileFeed {
  /// The pinned posts of the profile's person (NIP-51, kind 10001): their own alone, not those they deleted, nor muted
  /// ones, unless they are muted themselves (whoever opens their profile came to look at them).
  public func pins() throws -> ProfilePins {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard case .author(let author) = subject,
      let list = try store.events(matching: Filter(authors: [author], kinds: [PinList.kind], limit: 1)).first
    else { return .none }
    let pins = PinList.pins(in: list).prefix(ProfilePins.limit)
    guard !pins.isEmpty else { return .none }
    let stored = Dictionary(
      try store.events(matching: Filter(ids: pins.map(\.id))).map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    let own = pins.compactMap { stored[$0.id] }.filter { $0.kind == 1 && $0.pubkey == author }
    let context = try HomeStoreReads.context(for: own, in: store) { _ in false }
    let verdict = mutes.verdict(on: own + context)
    let left = own.filter { !HomeStoreReads.isDeleted($0, by: context) }
    let hidden = mutes.people.contains(author) ? [] : verdict.ids
    var page = HomeStorePage(events: left.filter { !hidden.contains($0.id) }, context: context, cut: false)
    page.muted = verdict
    let missing = pins.filter { stored[$0.id] == nil }.map { pin in
      (pin.id, NoteHints(explicit: pin.relay.map { [$0] } ?? [], author: author, referencing: [list.id]))
    }
    return ProfilePins(page: page, order: left.map(\.id), missing: Dictionary(uniqueKeysWithValues: missing))
  }
}

/// The pinned post in a profile's list: a row of its own right below the header (`HomeMaterializer.pinRow`).
extension HomeTimelineSource {
  static let pinRowID = rowID(HomeMaterializer.pinRow)

  /// What is pinned now. The pinned post goes in as a late post does (R11): at once while its place is off screen, else
  /// at the next pull, so what is being read stays. A profile the reader has not touched yet is still opening, and takes
  /// it at once. Another post in its place, or none, follows the same rules.
  public func setPins(_ pins: ProfilePins) {
    guard hasHeader else { return }
    if let newest = pins.page.events.first {
      let update = materializer.pin(
        newest, more: pins.page.events.count - 1, context: pins.page.context, muted: ruling(pins.page.muted))
      if !update.isEmpty { pending.append(update) }
    } else {
      materializer.unpin()
    }
    let isOpening = profile?.moved != true
    let shows = indexByID[Self.pinRowID] != nil
    if let order = materializer.post(HomeMaterializer.pinRow)?.order {
      if !shows, !waits(\.isPin) {
        changes.waitLate(
          .insert(HomeMaterializer.pinRow, after: rowAbove(order)), request: nil, asked: isOpening, time: currentTime)
      }
    } else if shows, !waits({ $0 == .remove(Self.pinRowID) }) {
      let isOwn = wroteRow(Self.pinRowID)
      changes.waitLate(.remove(Self.pinRowID), request: nil, asked: isOpening || isOwn, time: currentTime)
    }
    check(pins.page.muted)
  }

  private func waits(_ which: (HomeLateChange) -> Bool) -> Bool {
    changes.waitingLate.contains { which($0.change) }
  }
}

extension HomeLateChange {
  fileprivate var isPin: Bool {
    if case .insert(HomeMaterializer.pinRow, _) = self { true } else { false }
  }
}
