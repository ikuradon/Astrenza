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

  /// A batch the store inserted has one of those it lacked, or takes one back.
  public func concerns(_ batch: [Event]) -> Bool {
    batch.contains { event in missing[event.id] != nil || page.events.contains(where: event.deletes) }
  }
}

extension ProfileFeed {
  /// The pinned posts of the profile's person (NIP-51, kind 10001), whoever wrote them: not those their author deleted,
  /// nor muted ones, unless the person is muted themselves (whoever opens their profile came to look at them).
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
    let notes = pins.compactMap { stored[$0.id] }.filter { $0.kind == 1 }
    let context = try HomeStoreReads.context(for: notes, in: store) { _ in false }
    let verdict = mutes.verdict(on: notes + context)
    let left = notes.filter { !HomeStoreReads.isDeleted($0, by: context) }
    let hidden = mutes.people.contains(author) ? [] : verdict.ids
    var page = HomeStorePage(events: left.filter { !hidden.contains($0.id) }, context: context, cut: false)
    page.muted = verdict
    let missing = pins.filter { stored[$0.id] == nil }.map { pin in
      // Their own where the tag names nobody, as an app that pins only these writes it.
      (pin.id, NoteHints(explicit: pin.relay.map { [$0] } ?? [], author: pin.author ?? author, referencing: [list.id]))
    }
    return ProfilePins(page: page, order: left.map(\.id), missing: Dictionary(uniqueKeysWithValues: missing))
  }
}

/// The pinned post in a profile's list: a row of its own right below the header (`HomeMaterializer.pinRow`).
extension HomeTimelineSource {
  static let pinRowID = rowID(HomeMaterializer.pinRow)

  /// What is pinned now, as the store has it. It is kept aside until it may show (`takePins()`), so what is being read
  /// stays: the row, another post in it and none at all follow one rule.
  public func setPins(_ pins: ProfilePins) {
    guard hasHeader else { return }
    profile?.waitingPins = pins
  }

  /// A pull: what is pinned shows, on screen too. The other late changes have a release of their own
  /// (`showWaitingChanges()`), which also follows the newest posts and a return to the screen, where a pin stays aside.
  public func showWaitingPins() {
    guard profile?.waitingPins != nil else { return }
    profile?.pinsAsked = true
  }

  /// Takes the pins kept aside once they may show.
  func takePins() {
    guard let pins = profile?.waitingPins, mayShow(pins) else { return }
    profile?.waitingPins = nil
    profile?.pinsAsked = false
    if let newest = pins.page.events.first {
      let update = materializer.pin(
        newest, more: pins.page.events.count - 1, context: pins.page.context, muted: ruling(pins.page.muted))
      if !update.isEmpty { pending.append(update) }
    } else {
      materializer.unpin()
    }
    // Judged already: `asked`, so it applies in this tick.
    switch (indexByID[Self.pinRowID] != nil, materializer.post(HomeMaterializer.pinRow) != nil) {
    case (false, true): changes.waitLate(pinInsert, request: nil, asked: true, time: currentTime)
    case (true, false): changes.waitLate(.remove(Self.pinRowID), request: nil, asked: true, time: currentTime)
    default: break
    }
    check(pins.page.muted)
  }

  /// Not while the list decelerates. At once while the profile is still opening (the reader has not touched it yet), at a
  /// pull, and where nothing being read moves: the place is off screen, or its post stays. A post its author deleted
  /// makes way for the next one at once; the last one goes like any deleted post, at once when the account deleted it.
  private func mayShow(_ pins: ProfilePins) -> Bool {
    guard let hold = growthHold else { return true }
    if hold.holdsStructure() { return false }
    guard let profile, profile.moved, !profile.pinsAsked else { return true }
    let newest = pins.page.events.first?.id
    guard indexByID[Self.pinRowID] != nil, let shown = materializer.post(HomeMaterializer.pinRow) else {
      return newest == nil || !isOnScreen(pinInsert)
    }
    if shown.repostTarget == newest.map(PostName.id) { return true }
    if shown.card?.note?.isDeleted == true, newest != nil || wroteRow(Self.pinRowID) { return true }
    return !isOnScreen(.remove(Self.pinRowID))
  }

  private var pinInsert: HomeLateChange {
    .insert(HomeMaterializer.pinRow, after: rowAbove(HomeOrder(createdAt: .max, id: HomeMaterializer.pinRow)))
  }

  private func isOnScreen(_ change: HomeLateChange) -> Bool {
    change.latePosition.map { growthHold?.isOnScreen($0) == true } ?? false
  }
}
