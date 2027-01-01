import Foundation
import HomeTimeline
import NostrKit
import Observation
import StoreCore
import SyncCore
import TimelineSources

/// The account's own custom emoji (NIP-51): its emoji list, which comes with its other lists and is asked for again when
/// a sheet to choose an emoji opens, and the sets that names. Those are asked from the relays of whoever made them when
/// the sheet opens, its own from all of its relays, and what is missing then from its read relays, where whoever
/// subscribed to a set in another app saw it.
@MainActor @Observable
final class AccountEmoji {
  private(set) var lists = EmojiLists(list: nil, sets: [])
  /// The sets the list names that nobody who was asked has.
  private(set) var notFound = 0

  /// So long a set is not asked for again: its maker may add to it, and one that was not found may come.
  private static let rest: TimeInterval = 24 * 3600
  /// The sets one question names, as a relay takes no question of any length, and what it may bring: all of them.
  private static let setsAtOnce = 50
  private static let pageSize = 500

  @ObservationIgnored private weak var writer: AccountWriter?
  /// When relays last said what they know of a set.
  @ObservationIgnored private var asked: [EventCoordinate: Date] = [:]
  /// Those that were looked for on mobile data, where fewer relays are asked.
  @ObservationIgnored private var askedOfFew: Set<EventCoordinate> = []
  /// Those that are being asked for.
  @ObservationIgnored private var asking: Set<EventCoordinate> = []
  @ObservationIgnored private var hasLooked = false
  /// The store is read for each list that comes, at the same time as for others: an older answer shows over no newer one.
  @ObservationIgnored private var reads = (begun: 0, shown: 0)

  init(writer: AccountWriter) { self.writer = writer }

  /// Returns when the relays had their say. The look goes on when the sheet that asked for it closes before: a silent
  /// relay takes longer than choosing an emoji, and who is asked after it would never be.
  func open(at now: Date = .now) async {
    hasLooked = true
    let look = Task {
      await withDiscardingTaskGroup { group in
        group.addTask { await self.lookForSets(at: now) }
        guard let writer, let sync = writer.sync else { return }
        // Another app may have changed it since this one started. Nothing waits for a silent relay, nor for the sets of
        // the list before.
        let question = QuerySpec.ownLists([EmojiLists.listKind], of: writer.account)
        for await update in await sync.query(question, readsLocal: false) {
          if case .ended = update { break }
          if case .stored = update { group.addTask { await self.lookForSets(at: now) } }
        }
      }
    }
    await look.value
  }

  /// Asks nobody.
  func readLists() async { await read() }

  /// A relay sent a newer list. A sheet that is open shows it, with the sets it names now; nobody else needs it yet.
  func listChanged() {
    guard hasLooked else { return }
    Task { await lookForSets(at: .now) }
  }

  // MARK: The relays

  private func lookForSets(at now: Date) async {
    let isMobileData = ResolverDisplay.shared.mobileData
    let wanted = await read().named.filter { set in
      if asking.contains(set) { return false }
      if !isMobileData, askedOfFew.contains(set) { return true }
      return asked[set].map { now.timeIntervalSince($0) >= Self.rest } ?? true
    }
    asking.formUnion(wanted)
    defer { asking.subtract(wanted) }
    for start in stride(from: 0, to: wanted.count, by: Self.setsAtOnce) {
      let sets = Array(wanted[start..<min(start + Self.setsAtOnce, wanted.count)])
      for set in await answered(sets) {
        asked[set] = now
        if isMobileData { askedOfFew.insert(set) } else { askedOfFew.remove(set) }
      }
      await read()
    }
  }

  /// Asks for these sets, and returns those that somebody answered about.
  private func answered(_ sets: [EventCoordinate]) async -> [EventCoordinate] {
    let account = writer?.account
    async let own = answered(sets.filter { $0.pubkey == account }, areOwn: true)
    async let others = answered(sets.filter { $0.pubkey != account }, areOwn: false)
    return await own + others
  }

  /// `areOwn`: the account made them. The newest version may be on any one of its relays, as that of its lists, so all of
  /// them are asked, and nobody is left to be asked for what is missing then.
  private func answered(_ sets: [EventCoordinate], areOwn: Bool) async -> [EventCoordinate] {
    guard let sync = writer?.sync, !sets.isEmpty else { return [] }
    async let makers = isAnswered(Self.question(for: sets, areOwn: areOwn), by: sync)
    // A relay may go on sending a set its maker deleted.
    async let deletions = isAnswered(Self.question(forDeletionsOf: sets, areOwn: areOwn), by: sync)
    let isKnown = await (makers, deletions) == (true, true)
    if areOwn { return isKnown ? sets : [] }
    let missing = await read().missing.filter(sets.contains)
    let found = isKnown ? sets.filter { !missing.contains($0) } : []
    guard !missing.isEmpty else { return found }
    var question = Self.question(for: missing, areOwn: false)
    question.asksOwnRelays = true
    // With "My relays only" there is nobody else to ask, which says something only when those relays answered.
    return await isAnswered(question, by: sync, hasNobodyElse: isKnown) ? found + missing : found
  }

  private static func question(for sets: [EventCoordinate], areOwn: Bool) -> QuerySpec {
    question(to: sets, kind: EmojiLists.setKind, tags: ["d": Set(sets.map(\.identifier)).sorted()], areOwn: areOwn)
  }

  private static func question(forDeletionsOf sets: [EventCoordinate], areOwn: Bool) -> QuerySpec {
    question(to: sets, kind: 5, tags: ["a": sets.map(\.description).sorted()], areOwn: areOwn)
  }

  private static func question(
    to sets: [EventCoordinate], kind: Int, tags: [String: [String]], areOwn: Bool
  ) -> QuerySpec {
    var spec = QuerySpec(
      authors: Set(sets.map(\.pubkey)).sorted(), kinds: [kind], tags: tags, pages: 1, recordsCoverage: false)
    spec.pageSize = pageSize
    spec.asksEveryOwnRelay = areOwn
    return spec
  }

  /// Whether one of the relays asked answered. Some list always names a relay that is gone: waiting for that one's word
  /// would ask all of them each time the sheet opens. `hasNobodyElse`: that no relay is there to ask is an answer too.
  private func isAnswered(_ spec: QuerySpec, by sync: any AccountSync, hasNobodyElse: Bool = false) async -> Bool {
    var isAnswered = false
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers): isAnswered = isAnswered || !answers.answered.isEmpty
      case .ended(.complete): return true
      case .ended(.partial(let reasons)): return isAnswered || hasNobodyElse && reasons.contains(.noRelay)
      case .local, .stored, .found: break
      }
    }
    return false
  }

  // MARK: The store

  /// The sets the list names, and those of them that are not here though nobody deleted them.
  private struct Sets {
    var named: [EventCoordinate] = []
    var missing: [EventCoordinate] = []
  }

  /// Shows what the store has. One that cannot be read changes nothing.
  @discardableResult private func read() async -> Sets {
    guard let writer else { return Sets() }
    let account = writer.account
    reads.begun += 1
    let number = reads.begun
    let read = await writer.read { store in
      let list = try store.events(matching: Filter(authors: [account], kinds: [EmojiLists.listKind], limit: 1)).first
      let named = EmojiLists.sets(in: list)
      let sets =
        named.isEmpty
        ? []
        : try store.events(
          matching: Filter(
            authors: named.map(\.pubkey), kinds: [EmojiLists.setKind], tagValues: ["d": named.map(\.identifier)]))
      let deleted = try store.deleted(among: sets)
      let lists = EmojiLists(
        list: list, sets: sets.filter { !deleted.contains($0.id) }, loadable: HomeTimelineSource.isLoadable)
      return (lists, Sets(named: named, missing: try Self.missing(of: named, among: sets, in: store)))
    }
    guard let (found, sets) = read else { return Sets() }
    guard number > reads.shown else { return sets }
    reads.shown = number
    if found != lists { lists = found }
    let count = sets.missing.count { asked[$0] != nil }
    if count != notFound { notFound = count }
    return sets
  }

  nonisolated private static func missing(
    of named: [EventCoordinate], among sets: [Event], in store: any EventStore
  ) throws -> [EventCoordinate] {
    let here = Set(sets.map(EmojiLists.address(of:)))
    let missing = named.filter { !here.contains($0) }
    guard !missing.isEmpty else { return [] }
    let deletions = try store.events(
      matching: Filter(authors: missing.map(\.pubkey), kinds: [5], tagValues: ["a": missing.map(\.description)]))
    return missing.filter { set in
      !deletions.contains { deletion in
        deletion.pubkey == set.pubkey && deletion.tags.contains { $0.name == "a" && $0.value == set.description }
      }
    }
  }
}
