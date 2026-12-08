import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// Discovery (decision 0002, R10): the short-lived plan on the bootstrap relays. Its sessions have the discovery role (they
// count toward the socket cap, not the relay budget) and close when it finishes, unless the home plan uses the relay.
extension Sync {
  func beginDiscovery() async {
    // A discovery that is running goes on; a new one starts after it finished.
    if let phase = discovery?.phase, phase != .idle, phase != .done { return }
    discovery = DiscoveryMachine(account: account, bootstrap: settings.bootstrap, known: knownLists())
    discoveryResult = nil
    state.discovery = DiscoveryState()
    await feedDiscovery(.start)
  }

  func feedDiscovery(_ input: DiscoveryMachine.Input) async {
    guard var machine = discovery else { return }
    let commands = machine.handle(input, now: now)
    discovery = machine
    state.discovery.phase = machine.phase == .done ? .finished : .running(machine.phase)
    // A command list still running when `stop()` came is dropped there.
    for command in commands where !stopped { await executeDiscovery(command) }
  }

  private func executeDiscovery(_ command: DiscoveryMachine.Command) async {
    switch command {
    case .submit(let relay, let spec):
      let role = sessions[relay] ?? .discovery
      guard await ensureSession(relay, role: role), await pool.submit(spec, to: key(relay)) else {
        // No session there: the fetch ends at once without an answer, as an unreachable relay's would.
        inbox.append(.discovery(.failed(spec.id)))
        return
      }
    case .lookupNIP05(let authors):
      nip05Queue += authors
      startLookups()
    case .scheduleTimer(let at): timers.schedule(.discovery, at: at)
    case .cancelTimer: timers.cancel(.discovery)
    case .finished(let result): await discoveryFinished(result)
    }
  }

  private func discoveryFinished(_ result: DiscoveryResult) async {
    discoveryResult = result
    state.discovery.account = AccountSummary(result)
    nip05Queue = []
    let planned = Set(machine?.plan.relays ?? [])
    for (relay, role) in sessions.sorted(by: { $0.key < $1.key }) where role == .discovery && !planned.contains(relay) {
      await closeSession(relay)
    }
  }

  /// The stored kind 0, 3 and 10002 of the account and of the follows of its stored kind 3, for the cheap refetch
  /// (decision 0002): discovery asks only for versions newer than these. A store that cannot be read gives none, which
  /// only fetches everything again.
  func knownLists() -> [Event] {
    let kinds = [0, 3, 10_002]
    guard let own = try? store.events(matching: Filter(authors: [account], kinds: kinds)) else { return [] }
    let contactList = own.filter { $0.kind == 3 }.max { $0.createdAt < $1.createdAt }
    let follows = contactList.map(RelayLists.follows(contactList:)) ?? []
    guard !follows.isEmpty else { return own }
    var known = own
    for start in stride(from: 0, to: follows.count, by: Self.knownChunk) {
      let chunk = Array(follows[start..<min(start + Self.knownChunk, follows.count)])
      known += (try? store.events(matching: Filter(authors: chunk, kinds: kinds))) ?? []
    }
    return known
  }

  /// Authors per store query of `knownLists`, well under SQLite's bound parameters.
  static let knownChunk = 500

  // MARK: - NIP-05 (route step 3)

  /// Starts queued lookups up to the concurrency limit. Each reads the author's NIP-05 address from the newest kind 0
  /// in the store (discovery fetched it) and answers with the verified relays, or nil.
  func startLookups() {
    while !stopped, nip05Running < max(1, environment.nip05Concurrency), !nip05Queue.isEmpty {
      let author = nip05Queue.removeFirst()
      guard let address = nip05Address(of: author) else {
        inbox.append(.discovery(.nip05(author, relays: nil)))
        continue
      }
      nip05Running += 1
      let resolver = environment.nip05
      track { [weak self] in
        let relays = try? await resolver.verify(address, names: author)
        await self?.lookupEnded(author, relays: relays)
      }
    }
  }

  private func lookupEnded(_ author: PublicKey, relays: [String]?) async {
    nip05Running -= 1
    startLookups()
    await enqueue(.discovery(.nip05(author, relays: relays)))
  }

  private func nip05Address(of author: PublicKey) -> NIP05Address? {
    let profile = try? store.events(matching: Filter(authors: [author], kinds: [0], limit: 1)).first
    return profile.flatMap(ProfileMetadata.init(event:))?.nip05.flatMap(NIP05Address.init)
  }
}

/// What the entry field accepts: an `npub`, an `nprofile` (with or without `nostr:`), or a NIP-05 address.
public enum AccountEntry {
  public enum Failure: Error, Hashable, Sendable {
    case unrecognised
    case lookup(NIP05LookupError)
  }

  /// The account's key, and the relays its NIP-05 document lists (nil for a bech32 entry).
  public static func resolve(_ text: String, nip05: any NIP05Resolving) async throws(Failure) -> (
    PublicKey, relays: [String]?
  ) {
    var entry = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if entry.lowercased().hasPrefix("nostr:") { entry = String(entry.dropFirst(6)) }
    if let entity = try? NIP19Entity(bech32: entry) {
      switch entity {
      case .npub(let key): return (key, nil)
      case .nprofile(let pointer): return (pointer.pubkey, nil)
      default: throw .unrecognised
      }
    }
    guard let address = NIP05Address(entry) else { throw .unrecognised }
    do {
      let resolution = try await nip05.resolve(address)
      return (resolution.publicKey, resolution.relays)
    } catch {
      throw .lookup(error)
    }
  }
}
