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
  /// The text of the list's private part; nil when nothing on this device reads it. Throws while it cannot be read, and
  /// `MuteReadingRefused` when somebody who was asked did not want it read. It may take as long as a person does.
  func decrypt(_ content: String) async throws -> String?
}

/// Whoever reads the private part for the account said no or nothing: they are asked again only when the user wants the
/// lists read again.
public struct MuteReadingRefused: Error {
  public init() {}
}

/// What the account mutes (docs/spec.md, "Mutes"): the items made on this device and those of its NIP-51 list, compiled
/// into the rules the timelines apply. Here the list's private items are in memory only.
@MainActor @Observable
public final class MuteModel {
  public let account: PublicKey
  /// The mutes made on this device.
  public internal(set) var items: [MuteItem] = []
  /// The items of the account's list anyone can read, and those only its key can.
  public private(set) var publicItems: [MuteItem] = []
  public private(set) var privateItems: [MuteItem] = []
  /// The list has a private part that was not read: the account's key is missing, the device is locked, or a remote signer
  /// did not decrypt it.
  public private(set) var isPrivatePartUnread = false
  /// It is being read, which takes a moment with a key and may take minutes with a remote signer.
  public private(set) var isReadingPrivatePart = false
  /// What `privateItems` has is not what the newest list says, or nothing.
  public var lacksPrivatePart: Bool { isPrivatePartUnread || isReadingPrivatePart }
  /// The rules as compiled last. A mute whose time runs out while the app is open is left out at that moment; one that
  /// ran out while it stood still counts until `recompile()`. Each new set has a higher version.
  public private(set) var rules = MuteRules.none
  /// Whom the user could not unmute; an alert says why.
  public var notice: MuteNotice?
  /// The last change could not be saved, so nothing changed; an alert says it once.
  public var couldNotSave = false

  @ObservationIgnored let source: any MuteSource
  @ObservationIgnored let now: () -> Int64
  /// Returns after that long; a test's returns when the test says so.
  @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
  /// Waits for the next mute to end.
  @ObservationIgnored private var ending: Task<Void, Never>?
  /// The mutes of this device were read: before, a change would be saved over them.
  @ObservationIgnored private(set) var readItems = false
  @ObservationIgnored private var list: Event?
  @ObservationIgnored private var loading: Task<Void, Never>?
  /// The reading of the private part that runs, and whether what it reads or who reads it changed since it began.
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private var readsAgain = false
  /// Somebody did not want the private part read.
  @ObservationIgnored private var wasRefused = false
  /// The items the rules were compiled from.
  @ObservationIgnored private var compiled: [MuteItem] = []
  @ObservationIgnored private var followers: [Int: AsyncStream<MuteRules>.Continuation] = [:]
  @ObservationIgnored private var lastFollower = 0

  /// How long a launch waits for the private part: reading it takes some milliseconds, unless the Keychain is slow.
  static let privatePartWait = Duration.milliseconds(500)

  public init(
    account: PublicKey, source: any MuteSource, now: @escaping () -> Int64,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.account = account
    self.source = source
    self.now = now
    self.sleep = sleep
  }

  deinit { ending?.cancel() }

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

  /// Compiles the rules for now, without the items that ended: at every change, when one ends, at launch and at a pull to
  /// refresh. Nothing is told when they would say the same. Returns the rules now.
  @discardableResult
  public func recompile() -> MuteRules {
    let time = now()
    if items.contains(where: { $0.hasEnded(at: time) }) { items.removeAll { $0.hasEnded(at: time) } }
    waitForNextEnd()
    let all = MuteItem.inForce(items, list: publicItems + privateItems)
    guard all != compiled else { return rules }
    compiled = all
    rules = MuteRules(all, account: account, at: time, version: rules.version + 1)
    for follower in followers.values { follower.yield(rules) }
    return rules
  }

  private func waitForNextEnd() {
    ending?.cancel()
    ending = nil
    guard let end = items.compactMap(\.until).min() else { return }
    let left = Duration.seconds(max(1, end - now()))
    ending = Task { [weak self, sleep] in
      try? await sleep(left)
      if !Task.isCancelled { self?.recompile() }
    }
  }

  // MARK: - The account's list

  /// The relays were asked for the account's list: takes the stored one when it is another than before. At a pull a
  /// private part that was not read is tried again, whatever kept it.
  public func readList(isPull: Bool = false) async {
    let isNewer = await takeList()
    guard isNewer || (isPull && isPrivatePartUnread) else { return }
    await waitForPrivatePart(anew: isNewer)
    recompile()
  }

  /// The account's key or its remote signer was added or removed.
  public func keyChanged() async { await readPrivatePart(anew: true) }

  /// The app came to the front: a key that a locked device kept back can be read now, and a signer nobody reached may be
  /// reached. Somebody who refused is left alone. A mute may have ended while the app stood still.
  public func appBecameActive() async {
    recompile()
    if isPrivatePartUnread, !wasRefused { await readPrivatePart(anew: false) }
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
    await waitForPrivatePart(anew: false)
  }

  /// Reads the private part and waits for it at most `privatePartWait`; it goes on by itself when it takes longer.
  private func waitForPrivatePart(anew: Bool) async {
    let (waiting, done) = AsyncStream.makeStream(of: Never.self)
    Task {
      await readPrivatePart(anew: anew)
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

  /// Decrypts the list's private part and compiles the rules with it, one reading at a time: a remote signer may ask its
  /// user, who must not find a question for each time the app came to the front. `anew`: the list or its reader is
  /// another one now, so what a running reading brings counts no more, and the next one follows it.
  private func readPrivatePart(anew: Bool) async {
    if anew, reading != nil { readsAgain = true }
    let running =
      reading
      ?? Task {
        repeat {
          readsAgain = false
          await readPrivatePartOnce()
        } while readsAgain
        (reading, isReadingPrivatePart) = (nil, false)
        recompile()
      }
    reading = running
    await running.value
  }

  /// While it cannot be read, what was read before stays.
  private func readPrivatePartOnce() async {
    wasRefused = false
    guard let content = list?.content, !content.isEmpty else {
      (privateItems, isPrivatePartUnread) = ([], false)
      return
    }
    isReadingPrivatePart = true
    do {
      let text = try await source.decrypt(content)
      guard !readsAgain else { return }
      privateItems = text.map(MuteItem.items(privatelyListed:)) ?? []
      isPrivatePartUnread = text == nil
    } catch {
      guard !readsAgain else { return }
      isPrivatePartUnread = true
      wasRefused = error is MuteReadingRefused
    }
  }
}
