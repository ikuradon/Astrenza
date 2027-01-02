import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import Observation
import PushCore
import RelayCore

/// The push servers of all accounts (docs/spec.md, "Notifications"; decision 0020): which ones there are, what each says
/// of itself, and what is registered there. Nothing is asked of one before a page that lists it is opened, and nothing is
/// registered without a tap. `PushServers+Runs.swift` carries a registration out.
@MainActor @Observable
final class PushServers {
  /// One account at one server.
  struct Place: Hashable {
    let server: PushOrigin
    let account: PublicKey
  }

  enum Page: Hashable {
    case asking
    case read(PushServerDocument)
    case unreadable(PushServerDocument.Unreadable)
    case silent
  }

  /// Why a server is in the list of an account.
  enum Reason: Hashable {
    /// These relays of the account name it.
    case relays([RelayURL])
    case suggested
    /// The user typed its address, or uses it.
    case own
  }

  struct Offered: Hashable, Identifiable {
    let server: PushOrigin
    let reason: Reason
    var id: PushOrigin { server }
  }

  /// A registration on its way, or stopped on it.
  struct Run {
    var machine: PushRun
    /// Something that iOS may hold back did not come yet.
    var isLate = false
    /// Why the account did not sign, in the signer's case.
    var unsigned: WriteProblem?
  }

  /// What the account writes and signs with.
  typealias Signing = @MainActor (PublicKey, EventDraft) async throws(WriteProblem) -> Event

  @ObservationIgnored let parts: PushParts
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored let center: any AlertCenter
  @ObservationIgnored let now: () -> Int64
  /// Nil before the app has screens: nobody can have tapped.
  @ObservationIgnored var sign: Signing?
  /// What an account is told of; nil until that was read (`Alerts.choices`).
  @ObservationIgnored var choices: (PublicKey) -> AlertChoices? = { _ in nil }
  /// What is kept, by server. Nil until the Keychain was read.
  var records: [PushOrigin: PushRecord]?
  private(set) var pages: [PushOrigin: Page] = [:]
  /// The push server each relay names in its own page.
  private(set) var named: [RelayURL: PushOrigin] = [:]
  private(set) var readRelays: [PublicKey: [RelayURL]] = [:]
  /// The accounts whose relays are being asked.
  private(set) var looking: Set<PublicKey> = []
  private var typed: [PublicKey: [PushOrigin]] = [:]
  var runs: [Place: Run] = [:]
  /// Registrations being ended, and those that could not be.
  var ending: Set<Place> = []
  var notEnded: Set<Place> = []
  /// Their code is on its way back to the server, with no page open.
  @ObservationIgnored var activating: Set<Place> = []
  @ObservationIgnored var tasks: [Place: [Task<Void, Never>]] = [:]

  /// Nil: this build cannot receive push.
  var build: PushBuild? { parts.build }

  init(backend: any AccountBackend, center: any AlertCenter, now: @escaping () -> Int64) {
    (self.backend, self.center, self.now) = (backend, center, now)
    parts = backend.push
  }

  /// Reads what is kept. A Keychain that cannot be read on a locked device is asked again the next time.
  @discardableResult
  func open() -> [PushOrigin: PushRecord] {
    if let records { return records }
    guard build != nil, let kept = try? parts.records.records() else { return [:] }
    let new = Dictionary(uniqueKeysWithValues: kept.map { ($0.server, $0) })
    records = new
    return new
  }

  // MARK: Finding one

  /// Those of the account's own relays first, then the one this build suggests, then those the user typed or uses.
  func offered(to account: PublicKey) -> [Offered] {
    var offered: [Offered] = []
    func add(_ server: PushOrigin, _ reason: Reason) {
      if !offered.contains(where: { $0.server == server }) { offered.append(Offered(server: server, reason: reason)) }
    }
    let relays = readRelays[account] ?? []
    for relay in relays {
      guard let server = named[relay] else { continue }
      add(server, .relays(relays.filter { named[$0] == server }))
    }
    if let suggested = build?.suggested { add(suggested, .suggested) }
    for server in (typed[account] ?? []) + used(by: account) { add(server, .own) }
    return offered
  }

  /// The servers that have a registration of the account, or may have one.
  func used(by account: PublicKey) -> [PushOrigin] {
    (records ?? [:]).values.filter { $0.registrations[account] != nil }.map(\.server).sorted()
  }

  /// Reads which relays the account reads, and asks those for their pages, which every connection to them asks for anyway
  /// (`RelayPages`), and no other. Then the servers found are asked what they are.
  func look(for account: PublicKey) async {
    guard build != nil, looking.insert(account).inserted else { return }
    defer { looking.remove(account) }
    open()
    let relays = await PushLists.readRelays(of: account, in: backend)
    readRelays[account] = relays
    await withTaskGroup(of: (RelayURL, PushOrigin?).self) { group in
      for relay in relays {
        group.addTask { [page = parts.page] in (relay, await page(relay)?.pushGateway.flatMap(PushOrigin.init)) }
      }
      for await (relay, server) in group { named[relay] = server }
    }
    await withDiscardingTaskGroup { group in
      for one in offered(to: account) where !isRead(one.server) {
        group.addTask { await self.read(one.server) }
      }
    }
  }

  /// Asks the servers the account uses what they are now, and nobody else.
  func readUsed(by account: PublicKey) async {
    open()
    for server in used(by: account) where !isRead(server) { await read(server) }
  }

  private func isRead(_ server: PushOrigin) -> Bool { if case .read = pages[server] { true } else { false } }

  /// Asks the server what it is.
  @discardableResult
  func read(_ server: PushOrigin) async -> PushServerDocument? {
    if !isRead(server) { pages[server] = .asking }
    guard let request = PushServerDocument.address(of: server), let answer = await parts.ask(request) else {
      // What it said before still holds.
      if !isRead(server) { pages[server] = .silent }
      return document(of: server)
    }
    do {
      pages[server] = .read(try PushServerDocument(answer, from: server))
    } catch {
      pages[server] = .unreadable(error)
    }
    return document(of: server)
  }

  func document(of server: PushOrigin) -> PushServerDocument? {
    if case .read(let document) = pages[server] { document } else { nil }
  }

  /// Puts the server at `address` on the account's list; nil: it is no address the app may ask.
  func add(_ address: String, for account: PublicKey) -> PushOrigin? {
    guard let server = PushOrigin(address) else { return nil }
    if !offered(to: account).contains(where: { $0.server == server }) { typed[account, default: []].append(server) }
    return server
  }

  /// What the server would do for the account; nil until both were read.
  func offer(at place: Place) -> PushOffer? {
    guard let build, let document = document(of: place.server), let choices = choices(place.account) else { return nil }
    return PushOffer(
      of: document, by: build.bridge, for: choices, readRelays: readRelays[place.account] ?? [], named: named)
  }

  // MARK: What is registered

  func registration(at place: Place) -> PushRegistration? {
    records?[place.server]?.registrations[place.account].flatMap { $0.id == nil ? nil : $0 }
  }

  /// Other accounts of this phone there: whoever runs the server can tell that they are together.
  func others(at place: Place) -> [PublicKey] {
    (records?[place.server]?.registrations.keys).map { $0.filter { $0 != place.account } } ?? []
  }

  /// The account is told of something else than the server knows.
  func isUnsaved(_ place: Place) -> Bool {
    guard let registration = registration(at: place), let offer = offer(at: place) else { return false }
    return offer.differs(from: registration)
  }

  /// What the server is called: in its own words, or by its address.
  func name(of server: PushOrigin) -> String { document(of: server)?.name ?? records?[server]?.name ?? server.name }

  /// Keeps what changed, in the Keychain first. False: it was not taken, and nothing changed.
  func keep(_ change: PushRecord.Change, at server: PushOrigin) -> Bool {
    guard var record = open()[server] else { return false }
    record.take(change)
    return keep(record)
  }

  func keep(_ record: PushRecord) -> Bool {
    guard records != nil, (try? parts.records.save(record)) != nil else { return false }
    records?[record.server] = record
    return true
  }
}
