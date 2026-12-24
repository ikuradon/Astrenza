import Foundation
import HomeTimeline
import NostrKit
import Observation
import Store
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// Where the timelines the user defined stay on this device, per account, and the place they were left at.
protocol UserTimelineStore: Sendable {
  func userTimelines(of account: PublicKey) throws -> Data?
  func saveUserTimelines(_ timelines: Data, of account: PublicKey) throws
  /// `place`: `UserTimeline.place`.
  func position(in place: String, of account: PublicKey) -> any HomePositionStore
  func deletePlace(_ place: String, of account: PublicKey) throws
  /// Forgets whom this person follows: no timeline shows their Home any more.
  func forgetHome(of person: PublicKey, for account: PublicKey) throws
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
    try StoredHomePosition.delete(place, of: account, in: self)
  }

  func forgetHome(of person: PublicKey, for account: PublicKey) throws {
    try deleteDiscovery(of: person, account: account)
  }
}

/// The timelines of the account shown (docs/spec.md, "Timelines"): the menu in Home's title lists them, and "Edit
/// timelines" changes them.
@MainActor @Observable
final class TimelinesModel {
  private(set) var listed: [UserTimeline] = []
  /// The one in Home's place; `nil`: Home.
  private(set) var shown: UserTimeline?
  /// The names of the people whose Home a timeline shows, as their stored profiles have them.
  private(set) var names: [PublicKey: String] = [:]
  /// The last change could not be saved, so nothing changed; an alert says it once.
  var couldNotSave = false
  /// One was added away from Home: an alert says where it is, and shows it.
  var announced: UserTimeline?
  /// "Edit timelines" is open.
  var isEditing = false
  /// Shows the one chosen, and returns the save of the place the one before was left at.
  @ObservationIgnored var changed: (@MainActor () -> Task<Void, Never>?)?

  @ObservationIgnored let account: PublicKey
  @ObservationIgnored private let store: (any UserTimelineStore)?
  @ObservationIgnored private let events: (any EventStore)?
  /// Whom a NIP-05 address names, asked from its domain.
  @ObservationIgnored let lookUp: @MainActor (String) async throws(AccountEntry.Failure) -> PublicKey
  /// `nil` when they could not be read: a change would be saved over them.
  @ObservationIgnored private var timelines: UserTimelines? {
    didSet { (listed, shown) = (timelines?.listed ?? [], timelines?.shown) }
  }

  /// Reads them at once: the app opens on the one that was shown.
  init(
    account: PublicKey, store: (any UserTimelineStore)?, events: (any EventStore)? = nil,
    lookUp: @escaping @MainActor (String) async throws(AccountEntry.Failure) -> PublicKey = {
      _ throws(AccountEntry.Failure) in throw .unrecognised
    }
  ) {
    (self.account, self.store, self.events, self.lookUp) = (account, store, events, lookUp)
    guard let store, let stored = try? UserTimelines(stored: store.userTimelines(of: account)) else { return }
    timelines = stored
    (listed, shown) = (stored.listed, stored.shown)
    readNames()
  }

  /// Again whenever a timeline is added and once a person was looked for, which stores their profile.
  func readNames() {
    for case .home(let person)? in listed.map(\.subject) {
      let profile = try? events?.events(matching: Filter(authors: [person], kinds: [0], limit: 1)).first
      let name = profile.flatMap(ProfileMetadata.init(event:))?.shownName
      names[person] = HomeProfile(name: name, picture: nil).name.map(NotSentSection.line)
    }
  }

  func show(_ id: UserTimeline.ID?) {
    save { $0.show(listed.first { $0.id == id }) }
  }

  func add(_ contents: UserTimeline.Contents) {
    save { $0.add(UserTimeline(contents)) }
    readNames()
  }

  /// It keeps its source, its name and its place.
  func change(_ id: UserTimeline.ID, to condition: HomeCondition) {
    guard let timeline = listed.first(where: { $0.id == id }), timeline.contents?.condition != condition else { return }
    save { $0.change(id, to: condition) }
  }

  /// From a profile's or a hashtag's menu: one is enough there.
  func addAndAnnounce(_ subject: TimelineSubject) {
    guard !shows(subject) else { return }
    add(.own(subject))
    announced = listed.last { $0.contents == .own(subject) }
  }

  /// A timeline shows all of these posts already.
  func shows(_ subject: TimelineSubject) -> Bool { listed.contains { $0.contents == .own(subject) } }

  /// A name that is or could be a private key is not kept.
  func rename(_ id: UserTimeline.ID, to name: String) {
    guard let timeline = listed.first(where: { $0.id == id }), timeline.name != name,
      !SearchTerm.refusesToKeep(name)
    else { return }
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
        let stillShown = Set(listed.map(\.subject))
        for case .home(let person)? in deleted.map(\.subject) where !stillShown.contains(.home(of: person)) {
          try? store.forgetHome(of: person, for: account)
        }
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
