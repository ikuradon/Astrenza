import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What this device has of what people did with a post, for the card of a long press on its heart or its repost button
/// (docs/spec.md, "Long press"). Read from the store as it stands: no relay is asked for it.
public struct PostGlance: Hashable, Sendable {
  public enum Subject: Hashable, Sendable {
    case reactions
    /// And the quotes.
    case reposts
  }

  public enum Sign: Hashable, Sendable {
    case emoji(ReactionEmoji)
    case repost
    case quote
  }

  /// Those who did one thing with it.
  public struct Line: Hashable, Sendable {
    public let sign: Sign
    public let count: Int
    /// The names of the last of them, or their short keys, and how many people more there are.
    public let names: [String]
    public let others: Int
  }

  public let lines: [Line]
  /// Emoji there is no line for.
  public let others: Int

  static let mostLines = 3
  static let namesOfEach = 4
  /// Events read of a kind, at most, the newest.
  private static let limit = 500

  /// `named`: what stands for somebody without a name.
  public init(
    _ subject: Subject, of post: EventID, in store: any EventStore, mutes: MuteRules = .none,
    petnames: Petnames = .none, named shortKey: (PublicKey) -> String
  ) throws {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let kinds = subject == .reactions ? [7] : Repost.kinds.sorted()
    let acts = try store.events(matching: Filter(kinds: kinds, tagValues: ["e": [post.hex]], limit: Self.limit))
    let quotes =
      subject == .reactions
      ? [] : try PostQuotesFeed.page(of: post, in: store, below: nil, limit: Self.limit).events
    let ids = (acts + quotes).map(\.id.hex)
    let deletions = ids.isEmpty ? [] : try store.events(matching: Filter(kinds: [5], tagValues: ["e": ids]))
    let read = PostReactions(
      to: post, among: acts + deletions, leftOut: mutes.people, loadable: HomeTimelineSource.isLoadable)
    let muted = mutes.verdict(on: quotes).ids
    var quoters: [PublicKey] = []
    for quote in quotes where !muted.contains(quote.id) && !HomeStoreReads.isDeleted(quote, by: deletions) {
      quoters.append(quote.pubkey)
    }
    let groups: [(sign: Sign, people: [PublicKey])] =
      subject == .reactions
      ? read.groups.map { (.emoji($0.emoji), $0.people) } : [(.repost, read.reposters), (.quote, quoters)]
    let all = groups.filter { !$0.people.isEmpty }
    let shown = all.prefix(Self.mostLines).map { group in
      // One person may have quoted it twice.
      var names: [PublicKey] = []
      for person in group.people where names.count < Self.namesOfEach && !names.contains(person) {
        names.append(person)
      }
      let others = Set(group.people).count - names.count
      return (sign: group.sign, count: group.people.count, named: names, others: others)
    }
    let people = Set(shown.flatMap(\.named)).sorted()
    var names: [PublicKey: String] = [:]
    for event in people.isEmpty ? [] : try store.events(matching: Filter(authors: people, kinds: [0])) {
      names[event.pubkey] = ProfileMetadata(event: event).flatMap { HomeProfile($0, of: event).name }
    }
    lines = shown.map { line in
      Line(
        sign: line.sign, count: line.count,
        names: line.named.map { petnames.shownName(of: $0) ?? names[$0] ?? shortKey($0) }, others: line.others)
    }
    others = all.count - shown.count
  }

  public var isEmpty: Bool { lines.isEmpty }
}
