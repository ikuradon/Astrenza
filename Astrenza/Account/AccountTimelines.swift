import Foundation
import HomeTimeline
import NostrKit
import Observation
import Store
import TimelineSources

/// Where the timelines the user defined stay on this device, per account, and the place they were left at.
protocol UserTimelineStore: Sendable {
  func userTimelines(of account: PublicKey) throws -> Data?
  func saveUserTimelines(_ timelines: Data, of account: PublicKey) throws
  /// `place`: `UserTimeline.place`.
  func position(in place: String, of account: PublicKey) -> any HomePositionStore
  func deletePlace(_ place: String, of account: PublicKey) throws
}

extension GRDBStore: UserTimelineStore {
  private static let timelines = "timelines"

  func userTimelines(of account: PublicKey) throws -> Data? {
    try accountSettings(name: Self.timelines, account: account)
  }

  func saveUserTimelines(_ timelines: Data, of account: PublicKey) throws {
    try saveAccountSettings(timelines, name: Self.timelines, account: account)
  }

  func position(in place: String, of account: PublicKey) -> any HomePositionStore {
    StoredHomePosition(store: self, account: account, timeline: place)
  }

  func deletePlace(_ place: String, of account: PublicKey) throws {
    try deletePlace(account: account, timeline: place)
  }
}

/// The timelines of the account shown (docs/spec.md, "Timelines"): the menu in Home's title lists them, and "Edit
/// timelines" changes them.
@MainActor @Observable
final class TimelinesModel {
  private(set) var listed: [UserTimeline] = []
  /// The one in Home's place; `nil`: Home.
  private(set) var shown: UserTimeline?
  /// The last change could not be saved, so nothing changed; an alert says it once.
  var couldNotSave = false
  /// "Edit timelines" is open.
  var isEditing = false
  /// Shows the one chosen, and returns the save of the place the one before was left at.
  @ObservationIgnored var changed: (@MainActor () -> Task<Void, Never>?)?

  @ObservationIgnored private let account: PublicKey
  @ObservationIgnored private let store: (any UserTimelineStore)?
  /// `nil` when they could not be read: a change would be saved over them.
  @ObservationIgnored private var timelines: UserTimelines? {
    didSet { (listed, shown) = (timelines?.listed ?? [], timelines?.shown) }
  }

  /// Reads them at once: the app opens on the one that was shown.
  init(account: PublicKey, store: (any UserTimelineStore)?) {
    self.account = account
    self.store = store
    guard let store, let stored = try? UserTimelines(stored: store.userTimelines(of: account)) else { return }
    timelines = stored
    (listed, shown) = (stored.listed, stored.shown)
  }

  func show(_ id: UserTimeline.ID?) {
    save { $0.show(listed.first { $0.id == id }) }
  }

  func add(_ condition: HomeCondition) {
    save { $0.add(UserTimeline(condition)) }
  }

  func rename(_ id: UserTimeline.ID, to name: String) {
    guard let timeline = listed.first(where: { $0.id == id }), timeline.name != name else { return }
    save { $0.rename(id, to: name) }
  }

  func move(from offsets: IndexSet, to offset: Int) {
    var ids = listed.map(\.id)
    ids.move(fromOffsets: offsets, toOffset: offset)
    save { $0.order(ids) }
  }

  /// With the place it was left at.
  func delete(at offsets: IndexSet) {
    let deleted = offsets.map { listed[$0] }
    save(deleting: deleted) { timelines in for timeline in deleted { timelines.remove(timeline.id) } }
  }

  private func save(deleting deleted: [UserTimeline] = [], _ change: (inout UserTimelines) -> Void) {
    do {
      guard var new = timelines, let store else { throw CocoaError(.fileReadUnknown) }
      change(&new)
      try store.saveUserTimelines(new.storedForm(), of: account)
      timelines = new
      let placeSaved = changed?()
      guard !deleted.isEmpty else { return }
      Task { [account] in
        await placeSaved?.value
        for timeline in deleted { try? store.deletePlace(timeline.place, of: account) }
      }
    } catch {
      couldNotSave = true
    }
  }
}

extension UserTimelines {
  /// `nil`: none were ever saved.
  fileprivate init(stored: Data?) throws {
    if let stored { try self.init(stored: stored) } else { self.init() }
  }
}
