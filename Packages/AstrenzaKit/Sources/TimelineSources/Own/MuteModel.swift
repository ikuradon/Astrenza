import Foundation
import HomeTimeline
import NostrKit
import Observation
import StoreCore

/// Where `MuteModel` finds the mutes of one account, and keeps those made on this device.
@MainActor
public protocol MuteSource {
  /// The mutes made on this device as they were saved (`MuteItem.storedForm(of:)`); nil when there are none.
  func items() async throws -> Data?
  func save(_ items: Data) throws
  /// The account's newest stored NIP-51 mute list.
  func list() async throws -> Event?
  /// The text of the list's private part; nil when the account's key is not on this device. Throws while the key cannot
  /// be read.
  func decrypt(_ content: String) async throws -> String?
}

/// How long a mute made on this device lasts.
public enum MuteLength: CaseIterable, Hashable, Sendable {
  case day
  case week
  case forGood

  func end(from now: Int64) -> Int64? {
    switch self {
    case .day: now + 86_400
    case .week: now + 7 * 86_400
    case .forGood: nil
    }
  }
}

/// The person the user is asked about: how long to mute them, or told that this app cannot unmute them.
public struct MuteQuestion: Hashable, Sendable {
  public let person: PublicKey
  public let name: String
  /// Muted by the account's list from other apps, which is never changed here.
  public let isListed: Bool
}

/// What the account mutes (docs/spec.md, "Mutes"): the items made on this device and those of its NIP-51 list, compiled
/// into the rules the timelines apply. The list's private items are kept in memory only.
@MainActor @Observable
public final class MuteModel {
  public let account: PublicKey
  /// The mutes made on this device.
  public private(set) var items: [MuteItem] = []
  /// The items of the account's list anyone can read, and those only its key can.
  public private(set) var publicItems: [MuteItem] = []
  public private(set) var privateItems: [MuteItem] = []
  /// The list has a private part that was not read: the account's key is missing, or the device is locked.
  public private(set) var isPrivatePartUnread = false
  /// The rules as compiled last: a mute whose time ran out since then still counts (`recompile()`). Each new set has a
  /// higher version.
  public private(set) var rules = MuteRules.none
  /// What the user is asked before a person is muted, or told; a dialog shows it.
  public var question: MuteQuestion?
  /// The last change could not be saved, so nothing changed; an alert says it once.
  public var couldNotSave = false

  @ObservationIgnored private let source: any MuteSource
  @ObservationIgnored private let now: () -> Int64
  /// The mutes of this device were read: before, a change would be saved over them.
  @ObservationIgnored private var readItems = false
  @ObservationIgnored private var list: Event?
  @ObservationIgnored private var loading: Task<Void, Never>?
  /// Counts the readings of the private part: only the last one's result counts.
  @ObservationIgnored private var privateReadings = 0
  /// The items the rules were compiled from.
  @ObservationIgnored private var compiled: [MuteItem] = []
  @ObservationIgnored private var followers: [Int: AsyncStream<MuteRules>.Continuation] = [:]
  @ObservationIgnored private var lastFollower = 0

  /// How long a launch waits for the private part: reading it takes some milliseconds, unless the Keychain is slow.
  static let privatePartWait = Duration.milliseconds(500)

  public init(account: PublicKey, source: any MuteSource, now: @escaping () -> Int64) {
    self.account = account
    self.source = source
    self.now = now
  }

  // MARK: - For the timelines

  /// Reads what is stored, once. The first rows must wait for it, or what is muted would show for a moment.
  public func load() async {
    let running = loading ?? Task { await read() }
    loading = running
    await running.value
    if !readItems { loading = nil }
  }

  /// The rules now, then every new set while it is listened to.
  public func updates() -> AsyncStream<MuteRules> {
    let (stream, follower) = AsyncStream.makeStream(of: MuteRules.self, bufferingPolicy: .bufferingNewest(1))
    lastFollower += 1
    let id = lastFollower
    followers[id] = follower
    follower.onTermination = { [weak self] _ in Task { @MainActor in self?.followers[id] = nil } }
    follower.yield(rules)
    return stream
  }

  /// Compiles the rules for now, without the items that ended: at every change, at launch and at a pull to refresh.
  /// Nothing is told when they would say the same. Returns the rules now.
  @discardableResult
  public func recompile() -> MuteRules {
    let time = now()
    if items.contains(where: { $0.hasEnded(at: time) }) { items.removeAll { $0.hasEnded(at: time) } }
    let all = items + publicItems + privateItems
    guard all != compiled else { return rules }
    compiled = all
    rules = MuteRules(all, account: account, at: time, version: rules.version + 1)
    for follower in followers.values { follower.yield(rules) }
    return rules
  }

  // MARK: - The account's list

  /// The relays were asked for the account's list: takes the stored one when it is another than before.
  public func readList() async {
    guard await takeList() else { return }
    await readPrivatePart()
    recompile()
  }

  /// The account's key was added or removed.
  public func keyChanged() async {
    await readPrivatePart()
    recompile()
  }

  /// The app came to the front: a key that a locked device kept back can be read now.
  public func appBecameActive() async {
    if isPrivatePartUnread { await keyChanged() }
  }

  // MARK: - On this device

  /// Mutes something typed in or a person. False when it could not be saved.
  @discardableResult
  public func mute(_ kind: MuteItem.Kind, _ entry: String, for length: MuteLength) throws(MuteRefusal) -> Bool {
    let item = try MuteItem.checked(kind, entry, until: length.end(from: now()))
    return save(items.filter { $0.kind != item.kind || $0.value != item.value } + [item])
  }

  public func remove(_ item: MuteItem) { save(items.filter { $0 != item }) }

  public func isMuted(_ person: PublicKey) -> Bool { rules.people.contains(person) }

  /// "Mute" or "Unmute" was tapped for a person: asks for how long, or unmutes them, or says why it cannot.
  public func tapped(_ person: PublicKey, name: String) {
    let own = items.filter { $0.kind == .person && $0.value == person.hex }
    if !own.isEmpty, !save(items.filter { !own.contains($0) }) { return }
    let isListed = isMuted(person)
    if own.isEmpty || isListed { question = MuteQuestion(person: person, name: name, isListed: isListed) }
  }

  @discardableResult
  private func save(_ new: [MuteItem]) -> Bool {
    do {
      guard readItems else { throw CocoaError(.fileReadUnknown) }
      try source.save(try MuteItem.storedForm(of: new))
    } catch {
      couldNotSave = true
      return false
    }
    items = new
    recompile()
    return true
  }

  // MARK: - Reading

  private func read() async {
    do {
      items = try await source.items().map(MuteItem.items(stored:)) ?? []
      readItems = true
    } catch {
      // The store cannot be read: Home says so. The next timeline asks again.
    }
    await takeList()
    recompile()
    // The rest goes on by itself when it takes longer.
    let (waiting, done) = AsyncStream.makeStream(of: Never.self)
    Task {
      await keyChanged()
      done.finish()
    }
    let limit = Task {
      try? await Task.sleep(for: Self.privatePartWait)
      done.finish()
    }
    for await _ in waiting {}
    limit.cancel()
  }

  /// Whether the stored list is a newer one than the list known.
  @discardableResult
  private func takeList() async -> Bool {
    guard let stored = try? await source.list(), stored.pubkey == account, stored.kind == MuteItem.listKind,
      list.map({ ReplaceableKey.replaces(stored, $0) }) ?? true
    else { return false }
    list = stored
    publicItems = MuteItem.items(listed: stored.tags)
    return true
  }

  /// Decrypts the list's private part. While the key cannot be read, what was read before stays.
  private func readPrivatePart() async {
    privateReadings += 1
    let reading = privateReadings
    guard let content = list?.content, !content.isEmpty else {
      privateItems = []
      isPrivatePartUnread = false
      return
    }
    let text: String?
    do { text = try await source.decrypt(content) } catch {
      if reading == privateReadings { isPrivatePartUnread = true }
      return
    }
    guard reading == privateReadings else { return }
    privateItems = text.map(MuteItem.items(privatelyListed:)) ?? []
    isPrivatePartUnread = text == nil
  }
}
