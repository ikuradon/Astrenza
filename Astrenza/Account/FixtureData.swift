#if DEBUG
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import RelayPool
  import Sync
  import SyncCore

  /// Synthetic keys, names and example hosts only.
  enum FixtureData {
    static let account = key(1)
    static let relays = ["wss://relay.example.com", "wss://relay.example.org", "wss://relay.example.net"].map(
      RelayURL.init)

    /// The key of the fixture account that writes: the number 1, which everybody knows, so it can be no one's.
    static let writerNsec = "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqsmhltgl"
    static let writerKey = fixed(SecretKey(nsec: writerNsec))

    static func key(_ number: Int) -> PublicKey {
      // A lowercase hex number of 64 digits: a synthetic key, never a real account.
      fixed(PublicKey(hex: String(repeating: "0", count: 56) + String(format: "%08x", number)))
    }

    /// A value the fixture writes out itself, so it is always valid.
    static func fixed<Value>(_ value: Value?) -> Value {
      guard let value else { preconditionFailure("an invalid synthetic fixture value") }
      return value
    }

    static func summary(_ account: PublicKey) -> AccountSummary {
      var result = DiscoveryResult(account: account)
      result.follows = follows
      result.ownReadRelays = relays
      result.profile = Event(
        id: fixed(EventID(hex: String(repeating: "a", count: 64))), pubkey: account, createdAt: 1_800_000_000,
        kind: 0, tags: [], content: #"{"name":"Example Reader"}"#,
        sig: fixed(Signature(hex: String(repeating: "b", count: 128))))
      for follow in result.follows {
        result.routes[follow] = AuthorRoute(author: follow, relays: relays, source: .relayList)
      }
      return AccountSummary(result)
    }

    static let follows = (2...121).map(key)
    /// Nothing of them is on the account's own relays: one has a profile here, one has none.
    static let unseenFollows = [key(5), key(90)]

    /// The first three have no list, and the next five name relays nobody else does.
    private static func named(by offset: Int) -> [RelayURL] {
      switch offset {
      case 0..<3: []
      case 3..<8: [RelayURL("wss://garden-\(offset).example.org"), RelayURL("wss://small.example.net")]
      default: relays
      }
    }

    static func home(_ state: inout SyncState, now: Date, readsOwnRelays: Bool = false) {
      var plan = OutboxPlan()
      plan.follows = follows
      plan.relays = Array(relays.prefix(2))
      if readsOwnRelays { plan.mode = .ownRelays }
      for (offset, author) in follows.enumerated() where readsOwnRelays {
        plan.authorsByRelay[relays[offset % 2], default: []].append(author)
      }
      for (offset, author) in follows.enumerated() where !readsOwnRelays {
        switch offset {
        case 0..<3: plan.unrouted[author] = .noRoute
        case 3..<8: plan.unrouted[author] = .outsideBudget
        case 8..<10: plan.unrouted[author] = .unreachable
        default: plan.authorsByRelay[relays[offset % 2], default: []].append(author)
        }
      }
      let routes = Dictionary(
        uniqueKeysWithValues: follows.enumerated().map { offset, author in
          (
            author,
            AuthorRoute(author: author, relays: named(by: offset), source: offset < 100 ? .relayList : .bootstrap)
          )
        })
      state.plan = PlanSummary(plan, routes: routes)
      let unix = Int64(now.timeIntervalSince1970)
      for (index, relay) in relays.enumerated() {
        var diagnostics = RelayDiagnostics()
        diagnostics.authors = plan.authorsByRelay[relay]?.count ?? 0
        diagnostics.link = index < 2 ? .open : .waiting
        diagnostics.events = index < 2 ? 140 + 30 * index : 0
        diagnostics.failures = index < 2 ? 0 : 4
        diagnostics.degradedUntil = index < 2 ? nil : unix + 300
        diagnostics.resumeResults = index < 2 ? [.complete, .gap(unix - 7_200...unix - 3_600)] : []
        state.relays[relay] = diagnostics
      }
      state.relays[RelayURL("wss://small.example.net"), default: RelayDiagnostics()].refusedUntil = unix + 720
      state.ownFill = OwnFill(returned: unix - 600, posts: 312, times: (unix - 26_100)...(unix - 600))
      state.notes = [.retention(evicted: 0, shrunkCoverage: 0, sweptRelayRecords: 0)]
    }
  }
#endif
