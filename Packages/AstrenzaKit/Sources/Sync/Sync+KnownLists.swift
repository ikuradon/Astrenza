import NostrKit
import RelayCore
import StoreCore
import SyncCore

// What discovery knows before it asks.
extension Sync {
  /// The stored lists that discovery asks only newer versions of (decision 0002, cheap refetch): the account's own, or
  /// `person`'s, and those of the follows of its kind 3 it will ask for. Everybody's relay list, but the follow list and
  /// the profile only of those whose route in use is from elsewhere: nobody else's is asked, and a follow list is long to
  /// decode. One missing here, or in a store that cannot be read, is only fetched whole again.
  func knownLists(of person: PublicKey? = nil) -> [Event] {
    let account = person ?? account
    let own = (try? store.events(matching: Filter(authors: [account], kinds: [0, 3, 10_002]))) ?? []
    let contactList = own.filter { $0.kind == 3 }.max { $0.createdAt < $1.createdAt }
    var follows = contactList.map(RelayLists.follows(contactList:)) ?? []
    // Of somebody else's list, which may be of any length, discovery asks for these.
    if person != nil { follows = follows.suffix(TimelineSubject.followLimit) }
    let routes = (person == nil ? discoveryResult : side?.result)?.routes ?? [:]
    return own + known(of: follows, routes)
  }

  /// The same for the people of a list.
  func knownLists(for list: EventCoordinate) -> [Event] {
    let stored = try? storedList(list)
    let people = stored.flatMap(PeopleList.init(event:))?.people ?? []
    return [stored].compactMap(\.self) + newestStored(of: [list.pubkey], kinds: [10_002])
      + known(of: people.suffix(TimelineSubject.followLimit), side?.result?.routes ?? [:])
  }

  private func known(of people: [PublicKey], _ routes: [PublicKey: AuthorRoute]) -> [Event] {
    newestStored(of: people, kinds: [10_002])
      + newestStored(of: people.filter { routes[$0]?.source != .relayList }, kinds: [0, 3])
  }

  private func newestStored(of authors: [PublicKey], kinds: [Int]) -> [Event] {
    let size = max(1, environment.knownListChunk)
    return stride(from: 0, to: authors.count, by: size).flatMap { start in
      let chunk = Array(authors[start..<min(start + size, authors.count)])
      return (try? store.events(matching: Filter(authors: chunk, kinds: kinds))) ?? []
    }
  }
}
