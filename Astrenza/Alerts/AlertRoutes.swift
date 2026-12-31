import AlertCore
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

  /// Nil when the store cannot be read.
  @concurrent
  static func lists(
    for account: PublicKey, and people: [PublicKey], in store: any EventStore & Sendable
  ) async -> [Event]? {
    let kinds = [RelayLists.contactListKind, RelayLists.relayListKind]
    return try? store.events(matching: Filter(authors: [account] + people, kinds: kinds))
  }

  func asks(at now: Int64) -> [AlertLook.Ask] {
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
    return asks
  }
}
