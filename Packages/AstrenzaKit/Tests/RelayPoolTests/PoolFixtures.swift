import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool

/// Synthetic relays, accounts and events for the pool tests (R12: example.com hosts, throwaway keys).
enum PoolFixtures {
  static let relayA = RelayURL("wss://relay-a.example.com")
  static let relayB = RelayURL("wss://relay-b.example.com")
  static let relayC = RelayURL("wss://relay-c.example.com")
  static let account = TestSigner(label: "pool-account")
  static let author = TestSigner(label: "pool-author")
  static let note1 = author.sign(createdAt: 1_700_000_100, kind: 1, content: "synthetic note one")
  static let note2 = author.sign(createdAt: 1_700_000_090, kind: 1, content: "synthetic note two")
  static let notes = Filter(authors: [author.publicKey], kinds: [1], limit: 10)

  static func frame(_ message: RelayMessage) -> String {
    String(validating: message.encoded(), as: UTF8.self) ?? ""
  }

  static func stream(_ name: String, _ filter: Filter = notes) -> RequestSpec {
    RequestSpec(id: RequestID(name), mode: .stream, filters: [filter])
  }

  static func fetch(_ name: String, _ filter: Filter = notes) -> RequestSpec {
    RequestSpec(id: RequestID(name), mode: .fetch, filters: [filter])
  }

  /// Other fields (author, time, content) under `event`'s id and signature (the M2b-3 review's R1).
  static func impostor(of event: Event, author: TestSigner) -> Event {
    Event(
      id: event.id, pubkey: author.publicKey, createdAt: 1_700_000_500, kind: event.kind, tags: [],
      content: "synthetic impostor", sig: event.sig)
  }

  /// A copy of `event` with a signature over another id: the id matches, the signature does not.
  static func forged(_ event: Event) -> Event {
    let other = author.sign(createdAt: event.createdAt + 1, kind: event.kind, content: "other")
    return Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content, sig: other.sig)
  }
}

extension PoolTestBed {
  /// Client frames sent so far, decoded.
  var sent: [ClientMessage] {
    transport.sentTexts.compactMap { try? ClientMessage(json: Array($0.utf8)) }
  }

  var sentTypes: [String] { sent.map(\.type) }

  /// Subscription ids of the REQs sent so far.
  var reqIDs: [String] {
    sent.compactMap { if case .req(let id, _) = $0 { id } else { nil } }
  }

  var opens: Int {
    transport.actions.count { if case .open = $0 { true } else { false } }
  }

  var closes: [Int] {
    transport.actions.compactMap { if case .close(_, let code) = $0 { code } else { nil } }
  }

  var pings: Int {
    transport.actions.count { if case .ping = $0 { true } else { false } }
  }

  /// Opens a session and, unless told otherwise, lets its first socket open.
  func open(_ relay: RelayURL, role: RelayRole = .own, opened: Bool = true) async -> SessionKey {
    let key = await pool.openSession(relay: relay, account: PoolFixtures.account.publicKey, role: role)
    await pool.drain()
    if opened, role == .own { await self.relay(.opened) }
    return key
  }

  /// Event ids reported for a request, in order, across reports.
  func reportedEvents(_ id: String, key: SessionKey? = nil) async -> [EventID] {
    await events.flatMap { event -> [EventID] in
      guard case .events(let reportKey, let request, let verified) = event, request == RequestID(id),
        key == nil || reportKey == key
      else { return [] }
      return verified.map(\.id)
    }
  }

  func finished(_ id: String) async -> RequestOutcome? {
    await events.lazy.compactMap { event -> RequestOutcome? in
      if case .finished(_, let request, let outcome) = event, request == RequestID(id) { outcome } else { nil }
    }.first
  }
}
