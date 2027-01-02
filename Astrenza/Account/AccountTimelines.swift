import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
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
  /// Forgets whom this person follows, or whom a list names: no timeline shows those any more.
  func forgetPeople(of subject: TimelineSubject, for account: PublicKey) throws
  /// Forgets what was found for every other search of the account.
  func keepSearches(_ kept: [TimelineSearch: Set<RelayURL>], of account: PublicKey) throws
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

  func forgetPeople(of subject: TimelineSubject, for account: PublicKey) throws {
    try deleteDiscovery(of: subject, account: account)
  }

  func keepSearches(_ kept: [TimelineSearch: Set<RelayURL>], of account: PublicKey) throws {
    try dropSearches(of: account, besides: kept)
  }
}

/// The timelines of the account shown (docs/spec.md, "Timelines"): the menu in Home's title lists them, and "Edit
/// timelines" changes them.
@MainActor @Observable
final class TimelinesModel {
  private(set) var listed: [UserTimeline] = []
  /// The one in Home's place; `nil`: Home.
  private(set) var shown: UserTimeline?
  /// The names of the people a timeline is named after, from the user or their stored profiles, and the lists shown. In a
  /// title their mask stands for them (`name(of:)`).
  private(set) var names: [PublicKey: String] = [:]
  private(set) var petnames = Petnames.none
  private(set) var shownLists: [EventCoordinate: PeopleList] = [:]
  /// The account's search list (kind 10007), once a form asked for it.
  private var searchList: Event?
  /// The lines of notices put away on this run of the app, by timeline.
  private var putAway: [UserTimeline.ID: Set<String>] = [:]
  /// The last change could not be saved, so nothing changed; an alert says it once.
  var couldNotSave = false
  /// One was added away from Home: an alert says where it is, and shows it.
  var announced: UserTimeline?
  /// "Edit timelines" is open.
  var isEditing = false
  /// Shows the one chosen, and returns the save of the place the one before was left at.
  @ObservationIgnored var changed: (@MainActor () -> Task<Void, Never>?)?

  @ObservationIgnored let account: PublicKey
  /// The account's own lists, to choose from; `nil`: none can be read.
  @ObservationIgnored let lists: PeopleListsModel?
  @ObservationIgnored private let store: (any UserTimelineStore)?
  @ObservationIgnored private let events: (any EventStore)?
  /// "My relays only" is on, which holds for every timeline.
  @ObservationIgnored let readsOwnRelaysOnly: @MainActor () -> Bool
  @ObservationIgnored private let knownSearchRelays: @MainActor (Event?) -> SearchRelays?
  /// Whom a NIP-05 address names, asked from its domain.
  @ObservationIgnored let lookUp: @MainActor (String) async throws(AccountEntry.Failure) -> PublicKey
  /// `nil` when they could not be read: a change would be saved over them.
  @ObservationIgnored private var timelines: UserTimelines? {
    didSet { (listed, shown) = (timelines?.listed ?? [], timelines?.shown) }
  }

  /// Reads them at once: the app opens on the one that was shown.
  init(
    account: PublicKey, store: (any UserTimelineStore)?, events: (any EventStore)? = nil,
    lists: PeopleListsModel? = nil, readsOwnRelaysOnly: @escaping @MainActor () -> Bool = { false },
    searchRelays: @escaping @MainActor (Event?) -> SearchRelays? = { _ in nil },
    lookUp: @escaping @MainActor (String) async throws(AccountEntry.Failure) -> PublicKey = {
      _ throws(AccountEntry.Failure) in throw .unrecognised
    }
  ) {
    (self.account, self.store, self.events, self.lists) = (account, store, events, lists)
    (self.readsOwnRelaysOnly, knownSearchRelays, self.lookUp) = (readsOwnRelaysOnly, searchRelays, lookUp)
    guard let store, let stored = try? UserTimelines(stored: store.userTimelines(of: account)) else { return }
    timelines = stored
    (listed, shown) = (stored.listed, stored.shown)
    readNames()
  }

  /// Again whenever a timeline is added or changed and once a person or a list was looked for, which stores them.
  func readNames() {
    for subject in listed.compactMap(\.subject) {
      switch subject {
      case .home(let person): readName(of: person)
      case .list(let address, _): readList(at: address)
      case .filter(let filter): filter.posts.authors?.prefix(Self.namesShown).forEach(readName(of:))
      case .hashtags: break
      }
    }
  }

  func readName(of person: PublicKey) {
    let profile = try? events?.events(matching: Filter(authors: [person], kinds: [0], limit: 1)).first
    let name = profile.flatMap(ProfileMetadata.init(event:))?.shownName
    let known = petnames.profile(HomeProfile(name: name, picture: nil), of: person)?.unmasked.name
    names[person] = known.map(NotSentSection.line)
  }

  /// Also of a list that was deleted since: its timeline shows the people it named.
  private func readList(at address: EventCoordinate) {
    let versions = try? events?.events(matching: Filter(authors: [address.pubkey], kinds: [address.kind]))
    shownLists[address] = versions?.compactMap(PeopleList.init(event:)).first { $0.address == address }
    if shownLists[address]?.title == nil { readName(of: address.pubkey) }
  }

  /// A form may ask where a search goes: to the relays the Search tab asks.
  func readSearchList() {
    let list = Filter(authors: [account], kinds: [RelayLists.searchListKind], limit: 1)
    searchList = try? events?.events(matching: list).first
  }

  var searchRelays: SearchRelays? { knownSearchRelays(searchList) }

  /// What there is to say of the timeline shown, until it is put away. Line by line: a relay that is asked again or away
  /// for a moment has none, and with fewer lines there is nothing else to say.
  func notice(_ notice: SearchTimelineNotice?) -> SearchTimelineNotice? {
    guard let notice, let shown, !(putAway[shown.id] ?? []).isSuperset(of: notice.lines) else { return nil }
    return notice
  }

  func putAway(_ notice: SearchTimelineNotice) {
    if let shown { putAway[shown.id, default: []].formUnion(notice.lines) }
  }

  func show(_ id: UserTimeline.ID?) {
    save { $0.show(listed.first { $0.id == id }) }
  }

  func add(_ contents: UserTimeline.Contents) {
    save { $0.add(UserTimeline(contents)) }
    readNames()
  }

  /// It keeps its name and its place.
  func change(_ id: UserTimeline.ID, to contents: UserTimeline.Contents) {
    guard let timeline = listed.first(where: { $0.id == id }), timeline.contents != contents else { return }
    save { $0.change(id, to: contents) }
    readNames()
  }

  /// From the menu of a profile or a hashtag, or a list's own page: one is enough there.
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

  /// A list was deleted: its timelines go with it.
  func deleteTimelines(of list: EventCoordinate) {
    let shown = listed.indices.filter { if case .list(list, _)? = listed[$0].subject { true } else { false } }
    if !shown.isEmpty { delete(at: IndexSet(shown)) }
  }

  /// What the timelines listed ask relays to search for, and which relays.
  private var searches: [TimelineSearch: Set<RelayURL>] {
    var searches: [TimelineSearch: Set<RelayURL>] = [:]
    for case .filter(let filter)? in listed.map(\.subject) {
      guard let search = TimelineSearch(filter.posts, of: account) else { continue }
      searches[search, default: []].formUnion(filter.relays)
    }
    return searches
  }

  private func save(deleting deleted: [UserTimeline] = [], _ change: (inout UserTimelines) -> Void) {
    let searched = searches
    do {
      guard var new = timelines, let store else { throw CocoaError(.fileReadUnknown) }
      change(&new)
      try store.saveUserTimelines(new.storedForm(), of: account)
      timelines = new
      let placeSaved = changed?()
      let losesSearches = searched.contains { !$0.value.isSubset(of: searches[$0.key] ?? []) }
      guard !deleted.isEmpty || losesSearches else { return }
      Task { [account] in
        await placeSaved?.value
        if losesSearches { try? store.keepSearches(searches, of: account) }
        for timeline in deleted { try? store.deletePlace(timeline.place, of: account) }
        let stillShown = Set(listed.map(\.subject))
        for case let subject? in deleted.map(\.subject) where subject.owner != nil && !stillShown.contains(subject) {
          try? store.forgetPeople(of: subject, for: account)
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

extension TimelinesModel: NamesPeople {
  func setPetnames(_ petnames: Petnames) {
    guard petnames != self.petnames else { return }
    self.petnames = petnames
    for person in Array(names.keys) { readName(of: person) }
    readNames()
  }
}
