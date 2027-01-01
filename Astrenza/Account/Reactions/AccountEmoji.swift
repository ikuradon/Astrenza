import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import StoreCore
import SyncCore
import TimelineSources

/// The account's own custom emoji (NIP-51): its emoji list, which comes with its other lists and is asked for again when
/// a sheet to choose an emoji opens, and the sets that names. Those are asked from the relays of whoever made them when
/// the sheet opens, its own from all of its relays, and what is missing then from its read relays, where whoever
/// subscribed to a set in another app saw it.
///
/// The page of the settings with them all (docs/spec.md, "Custom emoji") and a set that is opened read it from here too.
@MainActor @Observable
final class AccountEmoji {
  /// What came of looking for a set.
  struct Look: Hashable {
    /// When relays last said what they know of it; nil: none ever did.
    var answeredAt: Date?
    /// On mobile data, where fewer relays are asked.
    var wasOfFew = false
    /// Those that answered. A question for the sets of several makers goes to the relays of all of them, and nobody can
    /// say which of those was asked for this one: they are not in here then, and `wasWithOthers` says so.
    var relays: Set<RelayURL> = []
    var wasWithOthers = false
  }

  private(set) var lists = EmojiLists(list: nil, sets: [])
  /// The sets the list names that are not here though nobody deleted them.
  private(set) var missing: Set<EventCoordinate> = []
  private(set) var looks: [EventCoordinate: Look] = [:]
  /// Those that are being asked for.
  private(set) var asking: Set<EventCoordinate> = []
  /// The relays are being asked for the list itself, and not every one of them answered when they last were.
  private(set) var isAskingForList = false
  private(set) var isUnsure = false
  /// Counts what relays sent of the sets: an opened one is read again then.
  private(set) var arrivals = 0
  /// What people call themselves whose picture was offered: a text has them by this name.
  private(set) var names: [PublicKey: String] = [:]

  /// So long a set is not asked for again: its maker may add to it, and one that was not found may come.
  private static let rest: TimeInterval = 24 * 3600
  /// The sets one question names, as a relay takes no question of any length, and what it may bring: all of them.
  private static let setsAtOnce = 50
  private static let pageSize = 500

  @ObservationIgnored private weak var writer: AccountWriter?
  @ObservationIgnored private var hasLooked = false
  @ObservationIgnored private var listQuestions = 0
  /// The store is read for each list that comes, at the same time as for others: an older answer shows over no newer one.
  @ObservationIgnored private var reads = (begun: 0, shown: 0)

  init(writer: AccountWriter) { self.writer = writer }

  /// The sets the list names that nobody who was asked has.
  var notFound: Int { missing.count { looks[$0]?.answeredAt != nil } }

  /// Returns when the relays had their say. The look goes on when the sheet that asked for it closes before: a silent
  /// relay takes longer than choosing an emoji, and who is asked after it would never be.
  func open(at now: Date = .now) async {
    hasLooked = true
    let look = Task {
      await withDiscardingTaskGroup { group in
        group.addTask { await self.lookForSets(at: now) }
        guard let writer, let sync = writer.sync else { return }
        self.asksForList(1)
        defer { self.asksForList(-1) }
        // Another app may have changed it since this one started. Nothing waits for a silent relay, nor for the sets of
        // the list before.
        let question = QuerySpec.ownLists([EmojiLists.listKind], of: writer.account)
        for await update in await sync.query(question, readsLocal: false) {
          if case .ended(let end) = update {
            self.isUnsure = end != .complete
            break
          }
          if case .stored = update { group.addTask { await self.lookForSets(at: now) } }
        }
      }
    }
    await look.value
  }

  private func asksForList(_ change: Int) {
    listQuestions += change
    isAskingForList = listQuestions > 0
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
      guard !asking.contains(set) else { return false }
      guard let look = looks[set], let time = look.answeredAt else { return true }
      return !isMobileData && look.wasOfFew || now.timeIntervalSince(time) >= Self.rest
    }
    asking.formUnion(wanted)
    defer { asking.subtract(wanted) }
    for start in stride(from: 0, to: wanted.count, by: Self.setsAtOnce) {
      keep(await looked(for: Array(wanted[start..<min(start + Self.setsAtOnce, wanted.count)]), at: now))
      await read()
    }
  }

  /// Looks for one set, whatever the account's list names, and returns when the relays had their say: of its maker, then
  /// those the account reads from, then those `hints` name. One that is here is asked for once a day, one that is not
  /// each time.
  func look(for set: EventCoordinate, hints: [RelayURL] = [], at now: Date = .now) async {
    let isHere = await found(set)?.set != nil
    if isHere, let time = looks[set]?.answeredAt, now.timeIntervalSince(time) < Self.rest { return }
    guard asking.insert(set).inserted else { return }
    defer { asking.remove(set) }
    var look = await looked(for: [set], at: now)[set] ?? Look()
    if !hints.isEmpty, let sync = writer?.sync, await !self.missing(of: [set]).isEmpty {
      var question = Self.question(for: [set], areOwn: false)
      question.relays = hints
      let answer = await self.answer(to: question, by: sync)
      look.relays.formUnion(answer.relays)
      if answer.isAnswered { look.answeredAt = now }
    }
    keep([set: look])
    await read()
  }

  /// Nobody's silence changes what others said.
  private func keep(_ new: [EventCoordinate: Look]) {
    looks.merge(new) { before, look in look.answeredAt == nil ? before : look }
  }

  /// Asks for these sets, and says of each who answered about it.
  private func looked(for sets: [EventCoordinate], at now: Date) async -> [EventCoordinate: Look] {
    let account = writer?.account
    async let own = looked(for: sets.filter { $0.pubkey == account }, areOwn: true, at: now)
    async let others = looked(for: sets.filter { $0.pubkey != account }, areOwn: false, at: now)
    return await own.merging(others) { first, _ in first }
  }

  /// `areOwn`: the account made them. The newest version may be on any one of its relays, as that of its lists, so all of
  /// them are asked, and nobody is left to be asked for what is missing then.
  private func looked(
    for sets: [EventCoordinate], areOwn: Bool, at now: Date
  ) async -> [EventCoordinate: Look] {
    guard let sync = writer?.sync, !sets.isEmpty else { return [:] }
    let isMobileData = ResolverDisplay.shared.mobileData
    async let makers = answer(to: Self.question(for: sets, areOwn: areOwn), by: sync)
    // A relay may go on sending a set its maker deleted.
    async let deletions = answer(to: Self.question(forDeletionsOf: sets, areOwn: areOwn), by: sync)
    let (sent, deleted) = await (makers, deletions)
    let isKnown = sent.isAnswered && deleted.isAnswered
    let hasOneMaker = Set(sets.map(\.pubkey)).count == 1
    let first = Look(
      answeredAt: isKnown ? now : nil, wasOfFew: isMobileData, relays: hasOneMaker ? sent.relays : [],
      wasWithOthers: !hasOneMaker)
    var looks = Dictionary(sets.map { ($0, first) }) { first, _ in first }
    guard !areOwn else { return looks }
    await read()
    let missing = await self.missing(of: sets)
    guard !missing.isEmpty else { return looks }
    var question = Self.question(for: missing, areOwn: false)
    question.asksOwnRelays = true
    let own = await answer(to: question, by: sync)
    for set in missing {
      var look = first
      look.relays.formUnion(own.relays)
      look.answeredAt = own.isAnswered ? now : nil
      // With "My relays only" those were asked at first and nobody else is there, which says something only when they
      // answered.
      if own.hadNobody { (look.answeredAt, look.relays, look.wasWithOthers) = (first.answeredAt, sent.relays, false) }
      looks[set] = look
    }
    return looks
  }

  private struct Answer {
    /// One of the relays asked answered. Some list always names a relay that is gone: waiting for that one's word would
    /// ask all of them each time the sheet opens.
    var isAnswered = false
    /// No relay is there to ask.
    var hadNobody = false
    var relays: Set<RelayURL> = []
  }

  private func answer(to spec: QuerySpec, by sync: any AccountSync) async -> Answer {
    var answer = Answer()
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers):
        answer.relays = answers.answered
        answer.isAnswered = answer.isAnswered || !answers.answered.isEmpty
      case .ended(.complete):
        answer.isAnswered = true
        return answer
      case .ended(.partial(let reasons)):
        answer.hadNobody = !answer.isAnswered && reasons.contains(.noRelay)
        return answer
      case .stored: arrivals += 1
      case .local, .found: break
      }
    }
    return Answer()
  }

  // MARK: The store

  /// What this device has of a set.
  enum Found: Hashable {
    case here(EmojiSet)
    /// Its maker deleted it.
    case deleted
    case missing

    var set: EmojiSet? { if case .here(let set) = self { set } else { nil } }
  }

  /// A set by its address, all of it; nil when the store cannot be read.
  func found(_ address: EventCoordinate) async -> Found? {
    await writer?.read { store in
      guard
        let event = try Self.events(of: [address], in: store).first(where: { EmojiLists.address(of: $0) == address })
      else { return try Self.missing(of: [address], among: [], in: store).isEmpty ? .deleted : .missing }
      if try store.deleted(among: [event]).contains(event.id) { return .deleted }
      return .here(EmojiSet(event, loadable: HomeTimelineSource.isLoadable))
    }
  }

  private func missing(of sets: [EventCoordinate]) async -> [EventCoordinate] {
    await writer?.read { store in try Self.missing(of: sets, among: Self.events(of: sets, in: store), in: store) } ?? []
  }

  /// Those of these sets that are here, and others of the same makers that have one of the names.
  nonisolated private static func events(of sets: [EventCoordinate], in store: any EventStore) throws -> [Event] {
    guard !sets.isEmpty else { return [] }
    return try store.events(
      matching: Filter(
        authors: sets.map(\.pubkey), kinds: [EmojiLists.setKind], tagValues: ["d": sets.map(\.identifier)]))
  }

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
      let sets = try Self.events(of: named, in: store)
      let deleted = try store.deleted(among: sets)
      let lists = EmojiLists(
        list: list, sets: sets.filter { !deleted.contains($0.id) }, loadable: HomeTimelineSource.isLoadable)
      return (lists, Sets(named: named, missing: try Self.missing(of: named, among: sets, in: store)))
    }
    guard let (found, sets) = read else { return Sets() }
    guard number > reads.shown else { return sets }
    reads.shown = number
    if found != lists { lists = found }
    if missing != Set(sets.missing) { missing = Set(sets.missing) }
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

// Somebody's picture is an emoji as well (`CustomEmoji.person`). All of this comes from the device.
extension AccountEmoji {
  /// The emoji used last, with the pictures people have by now, each once.
  func current(_ last: [ReactionEmoji]) async -> [ReactionEmoji] {
    let pictures = await pictures(of: last.compactMap(\.custom?.person))
    var seen: Set<ReactionEmoji> = []
    return last.map { emoji in
      emoji.custom?.person.flatMap { pictures[$0] }.map(ReactionEmoji.init) ?? emoji
    }.filter { seen.insert($0).inserted }
  }

  /// Of those whose profile is here and has one that can be loaded.
  func pictures(of people: [PublicKey]) async -> [PublicKey: CustomEmoji] {
    guard !people.isEmpty else { return [:] }
    let found = await writer?.read { store in
      try store.events(matching: Filter(authors: Set(people).sorted(), kinds: [0])).compactMap { event in
        ProfileMetadata(event: event).map { (event.pubkey, HomeProfile($0)) }
      }
    }
    let profiles = Dictionary(found ?? []) { newest, _ in newest }
    for (person, profile) in profiles { names[person] = profile.publicName }
    return Dictionary(
      uniqueKeysWithValues: profiles.compactMap { person, profile in profile.emoji(of: person).map { (person, $0) } })
  }

  func offered(_ person: SearchPerson) { names[person.id] = person.profile.publicName }

  /// What VoiceOver says for an emoji used last.
  func spoken(_ emoji: ReactionEmoji) -> String {
    guard let name = emoji.custom?.person.flatMap({ names[$0] }) else { return emoji.spoken }
    return String(localized: "Picture of \(name)", comment: "VoiceOver: a person's picture among the emoji used last")
  }

  /// Finds people by their names. It remembers every profile, so it goes with the sheet that asks.
  func suggestions() -> WritingSuggestions? {
    guard let writer, let store = try? writer.backend.timelineStore(for: writer.account) else { return nil }
    return WritingSuggestions(store: store, account: writer.account)
  }
}

extension HomeProfile {
  /// Their picture to react with or to write; nil without one: the planet that stands for it has no address to send.
  func emoji(of person: PublicKey) -> CustomEmoji? {
    picture.flatMap { HomeTimelineSource.isLoadable($0) ? CustomEmoji(pictureOf: person, at: $0) : nil }
  }
}

// What the relays are asked.
extension AccountEmoji {
  fileprivate static func question(for sets: [EventCoordinate], areOwn: Bool) -> QuerySpec {
    question(to: sets, kind: EmojiLists.setKind, tags: ["d": Set(sets.map(\.identifier)).sorted()], areOwn: areOwn)
  }

  fileprivate static func question(forDeletionsOf sets: [EventCoordinate], areOwn: Bool) -> QuerySpec {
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
}
