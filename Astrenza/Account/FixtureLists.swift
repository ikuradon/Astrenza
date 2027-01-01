#if DEBUG
  import NostrCrypto
  import NostrKit
  import RelayCore
  import StoreCore
  import Sync
  import SyncCore

  extension FixtureTimeline {
    /// The account's lists of people: a follow set with a private part, which names somebody the account does not follow,
    /// and a starter pack.
    static func lists(of account: PublicKey) -> [Event] {
      [
        list(of: account, PeopleList.followSetKind, "Walkers", [5, 6, 125], sealed: "a synthetic private part"),
        list(of: account, PeopleList.starterPackKind, "Synthetic starter pack", Array(2...13)),
      ].compactMap(\.self)
    }

    /// The follow set as another app named it since then.
    static func renamedList(of account: PublicKey) -> [Event] {
      [list(of: account, PeopleList.followSetKind, "Hikers", [5, 6, 125], at: start + 60)].compactMap(\.self)
    }

    private static func list(
      of account: PublicKey, _ kind: Int, _ title: String, _ people: [Int], sealed: String = "", at time: Int64 = start
    ) -> Event? {
      let tags: [Tag] = [["d", "list-\(kind)"], ["title", title]] + people.map { ["p", FixtureData.key($0).hex] }
      guard account == FixtureData.writerKey.publicKey else {
        return event(author: 1, at: time, kind: kind, tags: tags, content: sealed)
      }
      return try? FixtureData.writerKey.sign(EventDraft(kind: kind, content: sealed, tags: tags, createdAt: time))
    }
  }

  // The timelines with posts of their own, and the lists of people.
  extension FixtureSync {
    /// What it shows is stored by the time it is open. Nobody but the reader has a follow list, and only the account
    /// has lists of people.
    func open(_ subject: TimelineSubject, shownDownTo: Int64?) -> any OwnTimelineSync {
      switch subject {
      case .home(let person):
        guard person == FixtureTimeline.reader else { return BorrowedTimeline(self, people: [person]) }
        store(new: FixtureTimeline.readersPosts)
        return BorrowedTimeline(self, people: FixtureTimeline.readersFollows + [person])
      case .list(let address, _):
        store(new: FixtureTimeline.readersPosts)
        let list = try? store.peopleLists(of: address.pubkey).first { $0.address == address }
        return BorrowedTimeline(
          self, people: list?.people ?? []
        ) { $0.discovery.list = list.map { .init(isEmpty: $0.people.isEmpty, hasPrivatePart: $0.hasPrivatePart) } }
      case .filter(let filter) where filter.posts.search != nil:
        store(new: FixtureTimeline.onlyOnRelays)
        return BorrowedTimeline(self) { state in
          let asked = Set(filter.relays)
          if asked.contains(FixtureData.relays[1]) { state.leftOut[FixtureData.relays[1]] = .sortsByFit }
          if asked.contains(FixtureData.relays[2]) { state.sendsNoNews = [FixtureData.relays[2]] }
        }
      case .hashtags, .filter:
        store(new: FixtureTimeline.tagged)
        return BorrowedTimeline(self)
      }
    }

    private func store(new posts: [Event]) { stored(posts.filter { (try? store.event(id: $0.id)) == .none }) }

    /// The fixture's own store is all the relays there are, and they take a moment.
    func newest(_ list: EventCoordinate) async -> NewestRecord {
      try? await Task.sleep(for: .milliseconds(500))
      let stored = try? store.peopleLists(of: account).first { $0.address == list }
      return stored.map { .newest($0.event) } ?? .none
    }

    func refreshPeopleLists(_ came: @Sendable () async -> Void) async -> [RelayURL]? {
      let newer = store.takeKeptBack()
      // Time to open a list before its newer version is there: leaving the page that asks ends the wait.
      try? await Task.sleep(for: .seconds(newer.isEmpty ? 1 : 16))
      stored(newer)
      return []
    }
  }
#endif
