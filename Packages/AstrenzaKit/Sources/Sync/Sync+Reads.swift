import NostrKit
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Synchronization

/// What a session is opened for. Without a word about it, to read posts: the strictest of the three.
enum SessionUse: Sendable {
  case posts
  case request([Filter])
  /// To send what the account wrote, which is no reading: a reply goes where the person it is for reads.
  case writing
}

/// The read rule where the pool can ask it: the pool holds every request to it (`RelayPoolEnvironment.mayRead`), so one
/// on a session opened for something else is held as well.
final class ReadGate: Sendable {
  private let value: Mutex<ReadRule>
  /// The account's lists were read for the rule; until then it knows no own relay.
  private let loaded = Mutex(false)

  init(_ rule: ReadRule) { value = Mutex(rule) }

  var rule: ReadRule { value.withLock { $0 } }
  var isLoaded: Bool { loaded.withLock { $0 } }

  func load(_ rule: ReadRule) {
    value.withLock { $0 = rule }
    loaded.withLock { $0 = true }
  }
}

// "My relays only" (docs/spec.md, "Relays and data"): which relays may be read. Everything this shell reads goes through
// `ensureSession` and the pool's `submit`, and both ask the same rule; nothing that wants to read has to.
extension Sync {
  /// The rule by the account's stored lists and the read relays Home reads now.
  func updateReadRule() {
    guard readGate.rule.mode == .ownRelays else { return }
    let kinds = [RelayLists.contactListKind, RelayLists.relayListKind, RelayLists.messageRelayKind]
    readGate.load(
      ReadRule(
        mode: .ownRelays, account: account,
        lists: (try? store.events(matching: Filter(authors: [account], kinds: kinds))) ?? [],
        inUse: discoveryResult?.ownReadRelays ?? [], bootstrap: settings.bootstrap))
  }

  var readRule: ReadRule {
    if !readGate.isLoaded { updateReadRule() }
    return readGate.rule
  }

  func mayOpen(_ relay: RelayURL, for use: SessionUse) -> Bool {
    switch use {
    case .posts: readRule.allowsPosts(on: relay)
    case .request(let filters): readRule.allows(filters, on: relay)
    case .writing: true
    }
  }

  /// The query without the relays it names that may not be read: one with none left ends as a query without a relay to
  /// ask, not as one whose relays failed.
  func allowed(_ spec: QuerySpec) -> QuerySpec {
    guard let relays = spec.relays else { return spec }
    let filter = Filter(
      authors: spec.authors.isEmpty ? nil : spec.authors, kinds: spec.kinds, tagValues: spec.tags,
      search: spec.search)
    var spec = spec
    spec.relays = relays.filter { readRule.allows([filter], on: $0) }
    return spec
  }

  /// The configured index relays, for a question that may go to them: none in "My relays only".
  func readable(_ relays: [RelayURL]) -> [RelayURL] { relays.filter(readRule.allowsPosts) }
}
