import AlertCore
import Compose
import NostrKit
import RelayCore
import StoreCore
import SyncCore
import TimelineSources

/// Which relays a look for news asks for an account, and for what (docs/spec.md, "Notifications"; decision 0017): by the
/// relay lists this device has. Finding out more is for a launch.
struct AlertRoutes {
  let account: PublicKey
  let book: AlertBook
  /// The stored relay lists of the account and of the people whose posts it is told of.
  let lists: [Event]

  /// Messages go to the first two of the relays the account takes them on. Their dates say little, so a new one can be
  /// among the oldest: more of them are read.
  private static let (messageRelays, messagePages) = (2, 4)

  /// Nil when the store cannot be read.
  @concurrent
  static func lists(
    for account: PublicKey, and people: [PublicKey], in store: any EventStore & Sendable
  ) async -> [Event]? {
    let kinds = [RelayLists.contactListKind, RelayLists.relayListKind]
    let own = Filter(authors: [account], kinds: kinds + [RelayLists.messageRelayKind])
    let theirs = Filter(authors: people, kinds: kinds)
    return try? store.events(matching: own) + (people.isEmpty ? [] : store.events(matching: theirs))
  }

  /// `opensMessages`: the account's key can be read. Without it a message would only be a number of them, its own copies
  /// among them, so nobody is asked.
  func asks(at now: Int64, opensMessages: Bool) -> [AlertLook.Ask] {
    let own = book.relays(of: ReadRule.readRelays(of: account, lists: lists))
    var asks: [AlertLook.Ask] = []
    if !book.choices.kinds.isDisjoint(with: AlertKind.allCases.filter(\.isInMentions)) {
      asks += own.map { relay in
        AlertLook.Ask(
          relay: relay, kinds: MentionsFeed.kinds, tags: ["p": [account.hex]], begin: book.newsBegins(at: now))
      }
    }
    let people = book.choices.people
    if !people.isEmpty, !own.isEmpty {
      let theirs = AlertBook.relays(
        beside: own, reaching: people.map { QueryPlanner.writeRelays(of: $0, lists: lists) })
      asks += (own + theirs).map { relay in
        AlertLook.Ask(relay: relay, authors: people, kinds: [1], begin: book.postsBegin(at: now))
      }
    }
    if opensMessages, book.choices.kinds.contains(.message) {
      let inbox = MessageRoutes.relays(of: account, lists: lists).prefix(Self.messageRelays)
      asks += inbox.map { relay in
        AlertLook.Ask(
          relay: relay, kinds: [GiftWrap.kind], tags: ["p": [account.hex]], begin: book.newsBegins(at: now),
          lead: MessagesModel.lead, pages: Self.messagePages)
      }
    }
    return asks
  }
}
