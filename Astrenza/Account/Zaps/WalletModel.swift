import AccountKeys
import Compose
import Foundation
import NostrKit
import Observation
import RelayCore
import WalletCore
import ZapCore

/// How a zap ended.
enum ZapEnd: Hashable {
  case paid
  /// Proved: no money moved.
  case notPaid(ZapProblem)
  /// The wallet says so, however often, and nothing proves it, so the user looks there before another zap.
  case failed(WalletFailure.Reason)
  /// Nobody knows. The payment stays written down and is looked up; it is never paid again.
  case unknown(ZapPayment)
}

/// The account's own wallet (docs/spec.md, "Zaps"): the connection kept for it, the limit above which the app asks again,
/// and the payments it was asked for whose end is not known. One per `AccountWriter`.
///
/// This is the only place that asks a wallet to pay, and it does so once for a tap: the payment is written down before
/// the wallet is asked and struck out only when somebody says how it ended. One found at a launch was cut off, and is
/// looked up like one whose answer did not come.
@MainActor @Observable
final class WalletModel {
  struct Connected: Equatable {
    let key: PublicKey
    /// What the wallet calls itself.
    let name: String?
    let relays: [RelayURL]
  }

  /// What was last heard about a payment whose end is not known.
  enum Word: Hashable {
    case onItsWay
    case unknownToWallet
    case noAnswer(WalletFailure.Reason)
    /// The wallet that was asked is not the one connected now.
    case otherWallet
  }

  let account: PublicKey
  /// Nil without a wallet.
  private(set) var connected: Connected?
  /// The payments whose end is not known, the newest first.
  private(set) var payments: [ZapPayment] = []
  private(set) var words: [String: Word] = [:]
  /// The payments that are being made, and those being asked about.
  private(set) var underWay: Set<String> = []
  private(set) var checking: Set<String> = []
  /// How the payments of this launch ended.
  private(set) var ends: [String: ZapEnd] = [:]
  /// Why a payment failed, in the wallet's first answer: a look-up says only that it did.
  @ObservationIgnored private var failures: [String: WalletFailure.Reason] = [:]
  private(set) var limit = WalletModel.defaultLimit

  @ObservationIgnored private let backend: any AccountBackend
  @ObservationIgnored private var wallet: (any ZapWallet)?
  /// Nil while the store cannot be read: then nothing is paid either.
  @ObservationIgnored private var book: ZapBook?
  @ObservationIgnored private var isClosed = false
  /// Told once when a payment ends, and before that when nobody knows how it did.
  @ObservationIgnored var tells: (ZapPayment, ZapEnd) -> Void = { _, _ in }
  /// The pauses before a payment without an answer is asked about.
  @ObservationIgnored private let pauses: [Duration]

  /// In satoshis.
  static let defaultLimit: Int64 = 1_000

  init(
    account: PublicKey, backend: any AccountBackend,
    pauses: [Duration] = [.zero, .seconds(5), .seconds(20), .seconds(60)]
  ) {
    self.account = account
    self.backend = backend
    self.pauses = pauses
  }

  // MARK: - The account's session

  /// The account is shown, or the app came to the front: the Keychain that could not be asked on a locked device answers
  /// now, and what is not known is asked about.
  func open() {
    guard ZapFeature.isOn, !isClosed else { return }
    readBook()
    readConnection()
    guard !payments.isEmpty else { return }
    Task { await lookUpAll() }
  }

  /// The account is left. Whatever the wallet has not answered stays written down.
  func close() async {
    isClosed = true
    await wallet?.close()
  }

  private func readBook() {
    guard book == nil, let records = try? backend.records(for: account) else { return }
    let book = ZapBook(records: records, account: account)
    guard let kept = try? book.payments() else { return }
    (self.book, payments) = (book, kept)
    if let limit = try? book.limit() { self.limit = limit }
  }

  /// An error is no answer: what was known stays.
  private func readConnection() {
    do throws(AccountKeyError) {
      let kept = try backend.zaps.connections.connection(for: account)
      guard let kept else { return drop() }
      if wallet == nil { use(backend.zaps.makeWallet(kept), kept) }
    } catch {}
  }

  private func use(_ new: any ZapWallet, _ connection: WalletConnection) {
    wallet = new
    connected = Connected(key: connection.wallet, name: connection.name, relays: connection.relays)
  }

  private func drop() {
    guard let left = wallet else { return }
    (wallet, connected) = (nil, nil)
    Task { await left.close() }
  }

  // MARK: - Settings

  /// Connects the wallet whose address was pasted, once it answered. Returns why not; the words hold nothing of the
  /// address, which has the secret in it.
  func connect(_ address: String) async -> String? {
    var connection: WalletConnection
    do { connection = try WalletConnection(address) } catch { return Self.message(error) }
    let new = backend.zaps.makeWallet(connection)
    do throws(WalletFailure) {
      let information = try await new.information()
      if let refusal = Self.refusal(of: information) {
        await new.close()
        return refusal
      }
      connection.name = information.name
    } catch {
      // A wallet may keep its name to itself: it is there, and reads this connection.
      guard error.reason == .notOffered || Self.keepsToItself(error.reason) else {
        await new.close()
        return error.reason.message
      }
    }
    guard !isClosed, wallet == nil else {
      await new.close()
      return nil
    }
    do { try backend.zaps.connections.save(connection, for: account) } catch {
      await new.close()
      return String(
        localized: "The connection could not be saved in this device's Keychain. Unlock the device and try again.")
    }
    use(new, connection)
    return nil
  }

  private static func keepsToItself(_ reason: WalletFailure.Reason) -> Bool {
    guard case .refused(let code, _) = reason else { return false }
    return ["NOT_IMPLEMENTED", "RESTRICTED"].contains(code)
  }

  private static func refusal(of information: WalletInformation) -> String? {
    if information.isTestNetwork {
      return String(localized: "This wallet is for a test network. It was not connected.")
    }
    if !information.mayPay {
      return String(
        localized: "This connection is not allowed to pay. Make one in your wallet that is, and paste its address.")
    }
    return nil
  }

  private static func message(_ refusal: WalletConnection.Refusal) -> String {
    switch refusal {
    case .notAnAddress:
      String(localized: "This is not a whole wallet address (nostr+walletconnect://). Copy it again.")
    case .noRelay: String(localized: "This wallet address names no relay that Astrenza may use.")
    }
  }

  /// Forgets the wallet and its secret.
  func disconnect() throws(AccountKeyError) {
    try backend.zaps.connections.remove(for: account)
    drop()
  }

  /// Whether it was saved.
  func setLimit(_ new: Int64) -> Bool {
    guard let book, (try? book.save(limit: new)) != nil else { return false }
    limit = new
    return true
  }

  // MARK: - Paying

  /// The payment to the same person, for the same post, whose end is not known.
  func payment(to person: PublicKey, for post: EventID?) -> ZapPayment? {
    payments.first { $0.recipient == person && $0.post == post }
  }

  /// Asks the connected wallet to pay, once. Whoever calls it was told to by a tap that showed the amount and the
  /// person.
  func pay(_ invoice: ZapInvoice, for order: ZapOrder, now: Int64) async -> ZapEnd {
    guard !isClosed, let wallet else { return .notPaid(.wallet(.ended)) }
    let target = order.target
    let payment = ZapPayment(
      invoice, amount: order.amount, recipient: target.recipient, post: target.post?.id, wallet: wallet.key,
      startedAt: now)
    // The server gave one out twice: the wallet has been asked for it.
    if let asked = payments.first(where: { $0.id == payment.id }) { return .unknown(asked) }
    guard write([payment] + payments) else { return .notPaid(.notKept) }
    underWay.insert(payment.id)
    let outcome = await wallet.pay(invoice)
    underWay.remove(payment.id)
    switch outcome {
    case .paid: return end(payment, .paid)
    case .notPaid(let reason): return end(payment, .notPaid(.wallet(reason)))
    case .failed(let reason):
      failures[payment.id] = reason
      return await lookUp(payment)
    case .unknown(let reason):
      words[payment.id] = .noAnswer(reason)
      // It did answer, so it can say more at once.
      if reason == .unproven { await check(payment) }
      return ends[payment.id] ?? unknown(payment)
    }
  }

  private func unknown(_ payment: ZapPayment) -> ZapEnd {
    tells(payment, .unknown(payment))
    Task { await follow(payment) }
    return .unknown(payment)
  }

  /// The wallet says that the payment failed, which may only mean that it took too long: what the wallet knows of it
  /// counts more. When it knows nothing its first word stays, and proves nothing.
  private func lookUp(_ payment: ZapPayment) async -> ZapEnd {
    await check(payment)
    if let end = ends[payment.id] { return end }
    return Self.saysNoMore(words[payment.id]) ? failed(payment) : unknown(payment)
  }

  /// Never "not paid": that would bring the form back, and one more tap might pay a second time.
  private func failed(_ payment: ZapPayment) -> ZapEnd {
    end(payment, .failed(failures[payment.id] ?? .refused("PAYMENT_FAILED", nil)))
  }

  /// Whether asking again would bring nothing. A wallet that is too busy to answer may still know better.
  private static func saysNoMore(_ word: Word?) -> Bool {
    switch word {
    case .unknownToWallet, .noAnswer(.notOffered): true
    case .noAnswer(let reason): keepsToItself(reason)
    default: false
    }
  }

  // MARK: - Asking what became of a payment

  /// Asks about each payment whose end is not known.
  func lookUpAll() async {
    for payment in payments { await check(payment) }
  }

  /// A payment without an answer is asked about a few times by itself.
  private func follow(_ payment: ZapPayment) async {
    for pause in pauses {
      try? await Task.sleep(for: pause)
      guard !isClosed, payments.contains(payment) else { return }
      await check(payment)
    }
  }

  /// Asks the wallet what became of a payment, and the server that made the invoice, which can prove that it was paid.
  /// Neither can move money.
  func check(_ payment: ZapPayment) async {
    guard !isClosed, payments.contains(payment), !underWay.contains(payment.id),
      checking.insert(payment.id).inserted
    else { return }
    defer { checking.remove(payment.id) }
    let word: Word
    do throws(WalletFailure) {
      switch try await finding(payment) {
      case .paid:
        _ = end(payment, .paid)
        return
      case .failed:
        _ = failed(payment)
        return
      case .open: word = .onItsWay
      case .notFound: word = .unknownToWallet
      case nil: word = .otherWallet
      }
    } catch {
      word = .noAnswer(error.reason)
    }
    if let address = payment.verify, await backend.zaps.servers.provesPaid(payment.paymentHash, at: address) {
      _ = end(payment, .paid)
      return
    }
    if payments.contains(payment) { words[payment.id] = word }
  }

  /// Only the wallet that was asked can say anything.
  private func finding(_ payment: ZapPayment) async throws(WalletFailure) -> WalletFinding? {
    guard let wallet, wallet.key == payment.wallet else { return nil }
    return try await wallet.lookUp(payment)
  }

  /// The user looked in the wallet: the app need not ask any more.
  func forget(_ payment: ZapPayment) {
    guard !underWay.contains(payment.id), write(payments.filter { $0.id != payment.id }) else { return }
    words[payment.id] = nil
  }

  /// It is known how it ended.
  private func end(_ payment: ZapPayment, _ end: ZapEnd) -> ZapEnd {
    // One that cannot be struck out is looked up again at the next launch.
    if !write(payments.filter { $0.id != payment.id }) { payments.removeAll { $0.id == payment.id } }
    words[payment.id] = nil
    ends[payment.id] = end
    tells(payment, end)
    return end
  }

  /// False when nothing was written. After the account was left another session may keep the book.
  private func write(_ new: [ZapPayment]) -> Bool {
    guard !isClosed, let book, (try? book.save(new)) != nil else { return false }
    payments = new
    return true
  }
}
