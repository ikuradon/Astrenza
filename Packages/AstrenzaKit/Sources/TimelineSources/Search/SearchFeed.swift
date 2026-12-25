import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// Somebody a search found on this device.
public struct SearchPerson: Identifiable, Hashable, Sendable {
  public let id: PublicKey
  public let profile: HomeProfile
  public let isFollowed: Bool
}

/// Posts a search found, newest first, with what showing them needs. `next`: the store is read down to there, and holds
/// more below; `nil`: all of it is read.
public struct SearchPosts: Sendable {
  public var page: HomeStorePage
  public var next: TimelineCursor?
}

/// The search's store reads (docs/spec.md, "Search and hashtags"), off the main actor like Home's (`HomeFeed`). A read
/// goes over the store in steps, and ends between two of them when its task is cancelled: another word was typed.
public actor SearchFeed {
  private struct Known {
    let order: HomeOrder
    let profile: HomeProfile
    /// The name, the display name and the NIP-05 address.
    let texts: [FoldedText]
  }

  private let store: any EventStore & Sendable
  private var mutes: MuteRules
  /// What the posts found are folded by; `nil`: nothing.
  private var spam: SpamRules?
  /// The stored profiles by their person, as far as they are read; kept up to date with what the store inserts.
  private var people: [PublicKey: Known] = [:]
  /// Down to where they are read, and whether that was all. A read ends where the next letter somebody types cancels it, and
  /// the next one goes on from there: with many profiles none would ever get to its end.
  private var peopleRead: (below: TimelineCursor?, all: Bool) = (nil, false)

  /// Stored events read at once.
  static let step = 500
  /// Steps of one read: what was found among them shows before the store is read on, and another read gets its turn.
  static let stepLimit = 4
  /// Posts of one page.
  public static let pageLimit = 20
  static let peopleLimit = 50

  public init(store: any EventStore & Sendable, mutes: MuteRules = .none) {
    self.store = store
    self.mutes = mutes
  }

  // MARK: People

  /// The people whose name, display name or NIP-05 address holds the words: those the account follows first, then those
  /// whose name begins with them.
  public func people(_ words: SearchWords, follows: Set<PublicKey>) throws -> [SearchPerson] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let words = words.asName
    let found = try known().filter { words.areIn($0.value.texts) }.map { key, known in
      (
        person: SearchPerson(id: key, profile: known.profile, isFollowed: follows.contains(key)),
        begins: words.begin(known.texts)
      )
    }
    return found.sorted { lhs, rhs in
      if lhs.person.isFollowed != rhs.person.isFollowed { return lhs.person.isFollowed }
      if lhs.begins != rhs.begins { return lhs.begins }
      let names = (lhs.person.profile.name ?? "", rhs.person.profile.name ?? "")
      return names.0 != names.1 ? names.0 < names.1 : lhs.person.id < rhs.person.id
    }.prefix(Self.peopleLimit).map(\.person)
  }

  /// These, in their order, without those whose profile is not stored.
  func people(_ people: [PublicKey], follows: Set<PublicKey>) throws -> [SearchPerson] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let known = try known()
    return people.compactMap { key in
      known[key].map { SearchPerson(id: key, profile: $0.profile, isFollowed: follows.contains(key)) }
    }
  }

  private func known() throws -> [PublicKey: Known] {
    while !peopleRead.all {
      try Task.checkCancellation()
      let page = try store.timelinePage(
        matching: Filter(kinds: [0]), from: peopleRead.below, direction: .older, inclusive: false, limit: Self.step)
      for event in page { Self.learn(event, into: &people) }
      peopleRead = (page.last.map { TimelineCursor($0) }, page.count < Self.step)
    }
    return people
  }

  private static func learn(_ event: Event, into people: inout [PublicKey: Known]) {
    let order = HomeOrder(createdAt: event.createdAt, id: event.id)
    if let known = people[event.pubkey], !(order < known.order) { return }
    guard let metadata = ProfileMetadata(event: event) else { return }
    let texts = [metadata.name, metadata.displayName, metadata.nip05].compactMap(\.self).map(FoldedText.init)
    people[event.pubkey] = Known(
      order: order, profile: HomeProfile(metadata, of: event), texts: texts)
  }

  /// Those of `follows` without a stored profile: no search finds them by name.
  public func unnamed(among follows: [PublicKey]) throws -> [PublicKey] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let known = try known()
    return follows.filter { known[$0] == nil }
  }

  /// The profiles among what the store inserted.
  public func learn(_ batch: [Event]) {
    guard peopleRead.all || peopleRead.below != nil else { return }
    for event in batch where event.kind == 0 { Self.learn(event, into: &people) }
  }

  /// The relays the account's other apps search on, as its newest stored list has them (`SearchRelays`).
  public func searchList(of account: PublicKey) throws -> Event? {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try store.events(matching: Filter(authors: [account], kinds: [RelayLists.searchListKind], limit: 1)).first
  }

  // MARK: Posts

  /// The rules for the posts read from now on, by whom the account follows now.
  public func fold(by rules: SpamRules?) { spam = rules }

  /// The next stored posts whose text holds all the words, below `below` (`nil`: from the newest): `limit` at most, and
  /// those of a few steps down the store, which may be none.
  public func posts(
    _ words: SearchWords, below: TimelineCursor? = nil, limit: Int = pageLimit
  ) throws -> SearchPosts {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var events: [Event] = []
    var context: [Event] = []
    var verdict = HomeMuteVerdict(ids: [], version: mutes.version)
    var (cursor, more, steps) = (below, true, 0)
    while more, events.count < limit, steps < Self.stepLimit {
      try Task.checkCancellation()
      let read = try store.timelinePage(
        matching: Filter(kinds: [1]), from: cursor, direction: .older, inclusive: false, limit: Self.step)
      more = read.count == Self.step
      steps += 1
      var holding: [Event] = []
      for event in read {
        cursor = TimelineCursor(event)
        guard words.areIn([FoldedText(event.content)]) else { continue }
        holding.append(event)
        guard events.count + holding.count < limit else {
          more = true
          break
        }
      }
      let page = try shown(holding)
      events += page.events
      context += page.context
      verdict.ids.formUnion(page.muted.ids)
      verdict.spam.merge(page.muted.spam) { $1 }
    }
    var page = HomeStorePage(events: events, context: context, cut: more)
    page.muted = verdict
    return SearchPosts(page: page, next: more ? cursor : nil)
  }

  /// `posts` in their order, with their context, without those their authors deleted and those a mute leaves out.
  public func shown(_ posts: [Event]) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let context = try HomeStoreReads.context(for: posts, in: store) { _ in false }
    let verdict = mutes.verdict(on: posts, context: context, spam: spam)
    let events = posts.filter { !verdict.ids.contains($0.id) && !HomeStoreReads.isDeleted($0, by: context) }
    var page = HomeStorePage(events: events, context: context, cut: false)
    page.muted = verdict
    return page
  }

  /// A batch the store inserted that says something about what shows (`SearchSource.concerns`), with its own context.
  public func judged(_ batch: [Event]) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let context = try HomeStoreReads.context(for: batch, in: store) { _ in false }
    var page = HomeStorePage(events: [], context: batch + context, cut: false)
    page.muted = mutes.verdict(on: page.context)
    return page
  }

  /// New rules, for what shows and for every later read (`HomeFeed.judge`).
  public func judge(_ request: HomeMuteRequest) throws -> HomeMuteAnswer {
    dispatchPrecondition(condition: .notOnQueue(.main))
    mutes = request.rules
    return try HomeStoreReads.judge(request, in: store, spam: spam)
  }
}
