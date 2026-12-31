import AlertCore
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import Sync
import SyncCore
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

  private let backend: any AccountBackend
  /// The app, when it has a screen: iOS may have started it for this look only.
  private let app: () -> AppModel?
  private let books: AlertBooks
  private let limits: Limits
  private let now: () -> Int64
  private var look: AlertLook?
  private var network: Task<NetworkPathStatus?, Never>?
  private var isOver = false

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
      .filter { $0.1.choices.isOn && !$0.1.choices.kinds.isEmpty }
    let accounts = wanted.sorted { ($0.1.askedAt ?? 0) < ($1.1.askedAt ?? 0) }.map(\.0)
    guard !accounts.isEmpty, !isOver else { return }
    let network = Task { await self.path() }
    self.network = network
    let path = await network.value
    for account in accounts {
      guard !isOver else { return }
      if let path, clock.now - start < limits.asking { await ask(for: account, on: path) }
      let news = await news(of: account)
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

  /// The account shown has a sync already, paused while the app is away: what this look stores is handed to it. One that
  /// is not shown may have its outbox being sent, which stops for the look, as it does for a switch.
  private func ask(for account: PublicKey, on path: NetworkPathStatus) async {
    guard let app = app(), app.tabs?.session.account != account else { return await look(for: account, on: path) }
    // It was left just now, and finishes what was tapped there.
    guard app.closing[account] == nil else { return }
    await app.change { [weak app] in
      await app?.free(account)
      await self.look(for: account, on: path)
      app?.send(for: account)
    }
  }

  private func look(for account: PublicKey, on path: NetworkPathStatus) async {
    guard !isOver, let store = try? backend.timelineStore(for: account),
      let book = books.book(of: account, at: now()),
      let own = await Self.readRelays(of: account, in: store), !own.isEmpty, !isOver,
      let look = try? AlertLook(account: account, backend: backend)
    else { return }
    self.look = look
    let time = now()
    books.change(account, at: time) { $0.asked(at: time) }
    // Never a remote signer: it would light up somebody's other device at night. A relay that wants to know who is
    // reading is then left out, and so it is while the phone is locked.
    let signer = backend.keys.canSign(for: account) ? try? backend.keys.signer(for: account) : nil
    let question = AlertLook.Question(
      relays: book.relays(of: own), begin: book.newsBegins(at: time), now: time, path: path, signer: signer)
    await look.run(question, limit: limits.account) { [app] in
      guard let session = app()?.tabs?.session, session.account == account else { return nil }
      return session.sync
    }
    self.look = nil
  }

  /// Of the account's stored relay list; without one nothing is asked: finding out where it reads is for a launch.
  @concurrent
  private nonisolated static func readRelays(
    of account: PublicKey, in store: any EventStore & Sendable
  ) async -> [RelayURL]? {
    let filter = Filter(authors: [account], kinds: [RelayLists.relayListKind], limit: 1)
    return (try? store.events(matching: filter)).map { ReadRule.readRelays(of: account, lists: $0) }
  }

  // MARK: News

  /// What the store has that is to be told now, whoever brought it.
  private func news(of account: PublicKey) async -> [Alert] {
    let seen: TimelineCursor?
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
      spam: spam)
    return (try? await feed.news(question)) ?? []
  }

  /// The mutes made on this device and those of the account's list. Its private part is read with the account's key only,
  /// which a locked phone keeps back; the account shown has it in memory.
  private func mutes(of account: PublicKey) async -> MuteRules {
    if let session = app()?.tabs?.session, session.account == account {
      await session.mutes.load()
      return session.mutes.rules
    }
    let source = AccountMutes(account: account, backend: backend)
    let mutes = MuteModel(account: account, source: source, now: now)
    await mutes.load()
    return mutes.rules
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
