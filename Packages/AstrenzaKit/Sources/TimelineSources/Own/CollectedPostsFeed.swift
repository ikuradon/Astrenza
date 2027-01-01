import Dispatch
import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SyncCore

/// The posts the account collected, as the pages of its profile list them (docs/spec.md, "Profile").
public enum PostCollection: Hashable, Sendable {
  /// The public part of its list of bookmarks.
  case bookmarks
  /// What it reacted to, with any emoji.
  case reactions
}

/// A post the account collected: its name, which may be all that is known of it.
public struct CollectedPost: Hashable, Sendable {
  public let name: PostName
  public let hints: NoteHints
  /// When the account reacted to it. A list of bookmarks does not say when.
  public let time: Int64?

  public init(name: PostName, hints: NoteHints = NoteHints(), time: Int64? = nil) {
    (self.name, self.hints, self.time) = (name, hints, time)
  }
}

/// The store reads for such a page, off the main actor like Home's (`HomeFeed`).
public actor CollectedPostsFeed {
  private let store: any EventStore & Sendable
  private let collection: PostCollection
  private let account: PublicKey
  private var mutes: MuteRules

  public init(
    store: any EventStore & Sendable, collection: PostCollection, account: PublicKey, mutes: MuteRules = .none
  ) {
    (self.store, self.collection, self.account, self.mutes) = (store, collection, account, mutes)
  }

  /// What asks the relays for more of them: the newest list of bookmarks, or the reactions down from `until`. No
  /// coverage: what the account did is no timeline.
  public static func spec(
    of collection: PostCollection, by account: PublicKey, until: Int64? = nil, isMobileData: Bool = false
  ) -> QuerySpec {
    switch collection {
    case .bookmarks: .ownLists([BookmarkList.kind], of: account)
    case .reactions:
      QuerySpec(authors: [account], kinds: [7], until: until, pages: isMobileData ? 1 : 2, recordsCoverage: false)
    }
  }

  /// A batch the store inserted changes what is collected.
  public static func changes(_ collection: PostCollection, of account: PublicKey, _ batch: [Event]) -> Bool {
    let kind = collection == .bookmarks ? BookmarkList.kind : 7
    return batch.contains { $0.pubkey == account && ($0.kind == kind || $0.kind == 5) }
  }

  /// All the store knows of, the last collected first, each once; and whether the list has a private part besides.
  public func names() throws -> (posts: [CollectedPost], hidesSome: Bool) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    switch collection {
    case .bookmarks:
      let lists = try store.events(matching: Filter(authors: [account], kinds: [BookmarkList.kind]))
      guard let list = lists.max(by: { ReplaceableKey.replaces($1, $0) }) else { return ([], false) }
      let posts = BookmarkList.entries(in: list).map { entry in
        CollectedPost(
          name: entry.name,
          hints: NoteHints(
            explicit: entry.relay.map { [$0] } ?? [], author: entry.name.address?.pubkey, referencing: [list.id]))
      }
      return (posts, !list.content.isEmpty)
    case .reactions: return (try reactedTo(), false)
    }
  }

  private func reactedTo() throws -> [CollectedPost] {
    let own = try store.events(matching: Filter(authors: [account], kinds: [5, 7]))
    let takenBack = Set(own.filter { $0.kind == 5 }.flatMap { $0.tags(named: "e") }.compactMap(\.value))
    var seen: Set<PostName> = []
    return own.sorted(by: Event.listedBefore).compactMap { reaction in
      // A "-" is a dislike (NIP-25), as for the heart (`OwnActivity`).
      guard reaction.kind == 7, reaction.content != "-", !takenBack.contains(reaction.id.hex),
        let (name, author) = Self.target(of: reaction), seen.insert(name).inserted
      else { return nil }
      let relays = reaction.tags.filter { $0.value == name.tagValue }.compactMap { $0[2] }
      return CollectedPost(
        name: name, hints: NoteHints(explicit: relays, author: author, referencing: [reaction.id]),
        time: reaction.createdAt)
    }
  }

  /// An article by its address: the version the reaction names may be gone.
  private static func target(of reaction: Event) -> (name: PostName, author: PublicKey?)? {
    guard let target = HomeActivity.target(of: reaction) else { return nil }
    let kind = reaction.tags(named: "k").last?.value
    if kind.map({ $0 == String(PostKinds.article) }) ?? true,
      let address = reaction.tags(named: "a").last?.value.flatMap(EventCoordinate.init),
      let name = PostName(address)
    {
      return (name, address.pubkey)
    }
    return (.id(target.id), target.author)
  }

  /// The stored ones of these posts with what showing them needs, without those their authors deleted and those a mute
  /// leaves out.
  public func posts(named names: [PostName]) throws -> CollectedPage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let stored = try store.posts(named: names)
    let context = try HomeStoreReads.context(for: stored, in: store) { _ in false }
    let verdict = mutes.verdict(on: stored + context)
    let shown = stored.filter { !verdict.ids.contains($0.id) && !HomeStoreReads.isDeleted($0, by: context) }
    var page = HomeStorePage(events: shown, context: context, cut: false)
    page.muted = verdict
    var held = Set(stored.map { PostName.id($0.id) })
    held.formUnion(stored.map(\.lastingName))
    return CollectedPage(page: page, missing: names.filter { !held.contains($0) })
  }

  /// A batch the store inserted that says something about what shows (`PostRowsSource`), with its own context.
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
    return try HomeStoreReads.judge(request, in: store)
  }
}

/// Some of the collected posts as the store has them.
public struct CollectedPage: Sendable {
  public let page: HomeStorePage
  /// Those it does not hold.
  public let missing: [PostName]
}
