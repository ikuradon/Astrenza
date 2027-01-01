import Accessibility
import Compose
import Foundation
import NostrCrypto
import NostrKit
import Observation
import RelayCore
import StoreCore
import SwiftUI
import Sync
import TimelineSources

/// The account's own lists of people (docs/spec.md, "Lists"), as the device holds them. A screen that shows them asks
/// the account's relays for them when it opens.
@MainActor @Observable
final class PeopleListsModel {
  private(set) var lists: [PeopleList] = []
  /// The relays are being asked.
  private(set) var isAsking = false
  /// Not every relay answered when they were asked last, or one was left out on mobile data: a list may be missing, or
  /// have changed.
  private(set) var isUnsure = false
  /// The lists being changed: the relays are asked for the newest version first, which takes a moment.
  private(set) var changing: Set<EventCoordinate> = []
  private(set) var isMaking = false
  /// Why the last change was not written.
  private(set) var problem: WriteProblem?
  /// Whose lists the sheet over a profile shows.
  var choosing: ListedPerson?
  @ObservationIgnored private weak var writer: AccountWriter?

  init(writer: AccountWriter) { self.writer = writer }

  var canWrite: Bool { writer?.canWrite == true }
  var remote: RemoteSignerModel? { writer?.remote }

  func list(at address: EventCoordinate) -> PeopleList? { lists.first { $0.address == address } }

  func open() async {
    problem = nil
    await read()
    guard !isAsking, let sync = writer?.sync else { return }
    isAsking = true
    // What one relay has shows while another one is silent.
    let silent = await sync.refreshPeopleLists { [weak self] in await self?.read() }
    isUnsure = silent?.isEmpty != true
    isAsking = false
    await read()
  }

  /// What the store has, by name.
  private func read() async {
    guard let account = writer?.account else { return }
    let stored = await writer?.read { store in try store.peopleLists(of: account) } ?? []
    lists = stored.sorted {
      let order = $0.shownTitle.localizedStandardCompare($1.shownTitle)
      return order == .orderedSame ? $0.address.description < $1.address.description : order == .orderedAscending
    }
  }

  // MARK: Changes

  func put(_ person: PublicKey, on list: PeopleList, _ isIn: Bool) async {
    await change(list) { .peopleList($0, with: person, isIn, createdAt: $1) }
  }

  func rename(_ list: PeopleList, to title: String) async {
    guard let title = Self.title(title) else { return }
    await change(list) { .peopleList($0, titled: title, createdAt: $1) }
  }

  /// Its timelines go with it. False: all of them are still there, and `problem` says why.
  func delete(_ list: PeopleList, with timelines: TimelinesModel) async -> Bool {
    guard await change(list, { .deletion(ofPeopleList: $0, createdAt: $1) }) else { return false }
    timelines.deleteTimelines(of: list.address)
    return true
  }

  /// False: there is no new list, and `problem` says why.
  func make(titled title: String, with people: [PublicKey] = []) async -> Bool {
    guard let writer, !isMaking, let title = Self.title(title) else { return false }
    isMaking = true
    defer { isMaking = false }
    return await write { () async throws(WriteProblem) in try await writer.makeList(titled: title, with: people) }
  }

  /// What a list can be called: `nil` for nothing, and for what could be a private key.
  static func title(_ text: String) -> String? {
    let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty || SearchTerm.refusesToKeep(title) ? nil : title
  }

  @discardableResult
  private func change(_ list: PeopleList, _ change: (Event, Int64) -> EventDraft?) async -> Bool {
    guard let writer, changing.insert(list.address).inserted else { return false }
    defer { changing.remove(list.address) }
    return await write { () async throws(WriteProblem) in try await writer.change(list.address, change) }
  }

  private func write(_ work: () async throws(WriteProblem) -> Void) async -> Bool {
    problem = nil
    do {
      try await work()
    } catch {
      problem = error
      AccessibilityNotification.Announcement(error.message).post()
      // Another app's change may have come with the answers.
      await read()
      return false
    }
    await read()
    return true
  }
}

/// Somebody to put on a list, or to take off one.
struct ListedPerson: Identifiable, Hashable {
  let id: PublicKey
  let name: String
}

extension PeopleList {
  /// Its name on one line; one without a name is called so.
  @MainActor var shownTitle: String { title.map(NotSentSection.line) ?? String(localized: "List without a name") }
}
