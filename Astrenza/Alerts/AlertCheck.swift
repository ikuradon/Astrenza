import AlertCore
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import RelayPool
import StoreCore
import Sync
import TimelineSources
import ZapCore

/// One look for news of the accounts that want notifications, while the app is not in front (docs/spec.md,
/// "Notifications"; decision 0017). iOS gives the app about 30 seconds for it.
@MainActor
final class AlertCheck {
  struct Limits {
    /// For the relays of one account.
    var account = Duration.seconds(8)
    /// No account's relays are asked any more.
    var asking = Duration.seconds(20)
    /// Everything ends.
    var all = Duration.seconds(25)
  }

  let backend: any AccountBackend
  /// The app, when it has a screen: iOS may have started it for this look only.
  let app: () -> AppModel?
  let books: AlertBooks
  private let limits: Limits
  let now: () -> Int64
  private var look: AlertLook?
  private var network: Task<NetworkPathStatus?, Never>?
  private(set) var isOver = false

  init(
    backend: any AccountBackend, app: @escaping () -> AppModel?, limits: Limits = Limits(), now: @escaping () -> Int64
  ) {
    self.backend = backend
    self.app = app
    books = AlertBooks(backend: backend)
    self.limits = limits
    self.now = now
  }

  /// The news of each account, the one asked longest ago first. Returns when all were looked at, after the last limit or
  /// `end()`.
  func run(found: (PublicKey, [Alert]) async -> Void) async {
    let clock = ContinuousClock()
    let start = clock.now
    let timer = Task { [limits] in
      guard (try? await Task.sleep(for: limits.all)) != nil else { return }
      self.end()
    }
    defer { timer.cancel() }
    let time = now()
    let wanted = backend.accounts.compactMap { account in books.book(of: account, at: time).map { (account, $0) } }
      .filter(\.1.choices.tellsAnything)
    let accounts = wanted.sorted { ($0.1.askedAt ?? 0) < ($1.1.askedAt ?? 0) }.map(\.0)
    guard !accounts.isEmpty, !isOver else { return }
    let network = Task {
      // The app was left just now, and its connections still stand: no more beside them.
      await backend.lifecycle.hasLeft()
      return await self.path()
    }
    self.network = network
    let path = await network.value
    for account in accounts {
      guard !isOver else { return }
      let messages = await look(for: account, on: clock.now - start < limits.asking ? path : nil)
      let news = await news(of: account) + messages
      guard !news.isEmpty else { continue }
      await found(account, news)
    }
  }

  /// Ends it early: what came until now counts. `run` returns soon after.
  func end() {
    isOver = true
    network?.cancel()
    look?.end()
  }

  /// The network as it is; nil when nothing may be asked over it. Low Data Mode is a wish that nothing goes on unasked.
  private func path() async -> NetworkPathStatus? {
    for await path in backend.networkPaths() { return path.available && !path.isConstrained ? path : nil }
    return nil
  }

  // MARK: Asking

  /// Asks its relays, unless there is no `path`, and opens its messages, which it returns.
  ///
  /// The account shown has a sync already, paused while the app is away: what this look stores is handed to it. One that
  /// is not shown may have its outbox being sent, which stops for the look, as it does for a switch.
  private func look(for account: PublicKey, on path: NetworkPathStatus?) async -> [Alert] {
    guard let app = app(), app.tabs?.session.account != account else {
      if let path { await ask(for: account, on: path) }
      return await messages(to: account)
    }
    // It was left just now, and finishes what was tapped there.
    guard app.closing[account] == nil else { return [] }
    var messages: [Alert] = []
    await app.change { [weak app] in
      await app?.free(account)
      if let path { await self.ask(for: account, on: path) }
      messages = await self.messages(to: account)
      app?.sendInFront(for: account)
    }
    return messages
  }

  private func ask(for account: PublicKey, on path: NetworkPathStatus) async {
    guard !isOver, let store = try? backend.timelineStore(for: account),
      let book = books.book(of: account, at: now()),
      let lists = await AlertRoutes.lists(for: account, and: book.choices.people, in: store), !isOver
    else { return }
    // Never a remote signer: it would light up somebody's other device at night. A relay that wants to know who is
    // reading is then left out, and so it is while the phone is locked.
    let signer = backend.keys.canSign(for: account) ? try? backend.keys.signer(for: account) : nil
    let time = now()
    let asks = AlertRoutes(account: account, book: book, lists: lists)
      .asks(at: time, opensMessages: signer != nil)
    guard !asks.isEmpty, let look = try? AlertLook(account: account, backend: backend) else { return }
    self.look = look
    books.change(account, at: time) { $0.asked(at: time) }
    let question = AlertLook.Question(asks: asks, now: time, path: path, signer: signer)
    await look.run(question, limit: limits.account) { [app] in
      guard let session = app()?.tabs?.session, session.account == account else { return nil }
      return session.sync
    }
    self.look = nil
  }

  // MARK: News

  /// What the store has that is to be told now, whoever brought it.
  private func news(of account: PublicKey) async -> [Alert] {
    let seen: MentionsSeen?
    do { seen = try backend.mentionMarks(for: account).mentionMarks(of: account)?.seen } catch { return [] }
    guard let store = try? backend.timelineStore(for: account), let book = books.book(of: account, at: now()) else {
      return []
    }
    let feed = MentionsFeed(
      store: store, account: account, mutes: await mutes(of: account), zaps: await zaps(of: account, in: store))
    let spam = await AccountSession.spamRules(
      of: account, folding: backend.settings(for: account).spamFolding, in: store)
    let question = NewsQuestion(
      book: book, seen: seen, now: now(), follows: await AccountSession.follows(of: account, in: store),
      spam: spam, petnames: await backend.petnames(of: account))
    return (try? await feed.news(question)) ?? []
  }

  /// The mutes made on this device and those of the account's list. Its private part is read with the account's key, or
  /// is what a remote signer read of it before; a locked phone keeps back both. The account shown has it in memory, where
  /// a mute may have ended while the app stood still, unless its signer did not read a newer list yet: then what it read
  /// before counts here too, and nobody is asked.
  func mutes(of account: PublicKey) async -> MuteRules { await muteModel(of: account).rules }

  func muteModel(of account: PublicKey) async -> MuteModel {
    if let session = app()?.tabs?.session, session.account == account {
      await session.mutes.load()
      session.mutes.recompile()
      guard session.mutes.lacksPrivatePart, session.mutes.privateItems.isEmpty else { return session.mutes }
    }
    let source = AccountMutes(account: account, backend: backend)
    let mutes = MuteModel(account: account, source: source, now: now)
    await mutes.load()
    return mutes
  }

  /// As the tab knew it last: no server is asked.
  private func zaps(of account: PublicKey, in store: any EventStore & Sendable) async -> ZapReceiver? {
    guard ZapFeature.isOn, let address = await Self.address(of: account, in: store),
      let records = try? backend.records(for: account)
    else { return nil }
    return try? ZapBook(records: records, account: account).receiptKey(of: address).map {
      ZapReceiver(account, address: address, receiptKey: $0)
    }
  }

  @concurrent
  private nonisolated static func address(
    of account: PublicKey, in store: any EventStore & Sendable
  ) async -> LightningAddress? {
    let filter = Filter(authors: [account], kinds: [0], limit: 1)
    return (try? store.events(matching: filter).first).flatMap { LightningAddress(profile: $0.content) }
  }
}
