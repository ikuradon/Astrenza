#if DEBUG
  import AccountKeys
  import Foundation
  import NostrCrypto
  import NostrKit
  import Synchronization
  import WalletCore
  import ZapCore
  import Zaps

  /// What zaps are made with in the fixture accounts and the tests (debug builds only): no network, no wallet and no
  /// money. The invoices can be paid by nobody (`Bolt11.MadeUp`).
  struct FixtureZaps {
    let connections = InMemoryWalletConnectionStore()
    let servers = FixtureZapServers()
    let wallet = FixtureWallet()
    let records = MemoryAccountRecords()

    var parts: ZapParts {
      ZapParts(connections: connections, servers: servers) { [wallet] in wallet.connect($0) }
    }
  }

  /// The servers of every `name@example.com`, in memory. They sign with the key of the fixture's remote signer, which
  /// everybody knows.
  final class FixtureZapServers: ZapAddressServers {
    static let key = FixtureSigner.own

    private struct State {
      var failure: ZapServerFailure?
      var asked: [LightningAddress] = []
      var requests: [Event] = []
      var proven: Set<String> = []
      var isHeld = false
      var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// The addresses somebody asked for, and the wishes to zap that got an invoice.
    var asked: [LightningAddress] { state.withLock { $0.asked } }
    var requests: [Event] { state.withLock { $0.requests } }
    var isHolding: Bool { state.withLock { !$0.held.isEmpty } }

    func fail(with failure: ZapServerFailure?) { state.withLock { $0.failure = failure } }
    /// The server can prove from now on that the invoice was paid.
    func prove(_ paymentHash: String) { state.withLock { _ = $0.proven.insert(paymentHash) } }
    /// Invoices wait until `release()`.
    func hold() { state.withLock { $0.isHeld = true } }
    func release() {
      let held = state.withLock { state in
        defer { (state.isHeld, state.held) = (false, []) }
        return state.held
      }
      for waiter in held { waiter.resume() }
    }

    func service(of address: LightningAddress) async throws(ZapServerFailure) -> ZapService {
      let failure = state.withLock { state in
        state.asked.append(address)
        return state.failure
      }
      if let failure { throw failure }
      let document = """
        {"tag":"payRequest","callback":"https://example.com/pay","minSendable":1000,"maxSendable":100000000000,
        "metadata":"[]","allowsNostr":true,"nostrPubkey":"\(Self.key.publicKey.hex)"}
        """
      do { return try ZapService(document: Data(document.utf8)) } catch { throw .service(error) }
    }

    func invoice(
      for request: Event, amount: Int64, from service: ZapService, of address: LightningAddress,
      now: @Sendable () -> Int64
    ) async throws(ZapServerFailure) -> ZapInvoice {
      if state.withLock({ $0.isHeld }) {
        await withCheckedContinuation { waiter in state.withLock { $0.held.append(waiter) } }
      }
      let failure = state.withLock { state in
        if state.failure == nil { state.requests.append(request) }
        return state.failure
      }
      if let failure { throw failure }
      let invoice = Bolt11.MadeUp(
        millisatoshis: amount, createdAt: now(), description: request.rawJSONString, preimage: request.id.hex)
      let answer = #"{"pr":"\#(invoice.text)","routes":[],"verify":"https://example.com/verify"}"#
      do {
        return try ZapInvoice(answer: Data(answer.utf8), amount: amount, request: request, now: now())
      } catch { throw .invoice(error) }
    }

    func provesPaid(_ paymentHash: String, at url: URL) async -> Bool {
      state.withLock { $0.proven.contains(paymentHash) }
    }
  }

  /// A wallet that writes down what it is asked to pay, and pays nothing.
  final class FixtureWallet: Sendable {
    private struct State {
      var information: Result<WalletInformation, WalletFailure> = .success(
        WalletInformation(name: "Example Wallet", isTestNetwork: false, mayPay: true))
      var outcome: @Sendable (Int64) -> PaymentOutcome = { _ in .paid }
      var finding: Result<WalletFinding, WalletFailure> = .success(.open)
      var delay = Duration.zero
      var paid: [String] = []
      var lookedUp: [String] = []
      var closed = 0
      var isHeld = false
      var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    private static let own = FixtureData.fixed(
      SecretKey(nsec: "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqzqs9fwtq"))
    /// The secret in its address, which can spend nothing: the number 5.
    static let secret = String(repeating: "0", count: 63) + "5"

    /// What its user would paste.
    static var address: String {
      "nostr+walletconnect://\(own.publicKey.hex)?relay=wss%3A%2F%2Frelay.example.com%2Fwallet&secret=\(secret)"
    }

    /// The invoices it was asked to pay, each as often as it was asked, and the payments it was asked about.
    var paid: [String] { state.withLock { $0.paid } }
    var lookedUp: [String] { state.withLock { $0.lookedUp } }
    var closed: Int { state.withLock { $0.closed } }
    var isHolding: Bool { state.withLock { !$0.held.isEmpty } }

    func informs(_ information: Result<WalletInformation, WalletFailure>) {
      state.withLock { $0.information = information }
    }
    /// How a payment of so many satoshis ends, `delay` after it was asked for.
    func ends(after delay: Duration = .zero, _ outcome: @escaping @Sendable (Int64) -> PaymentOutcome) {
      state.withLock { ($0.outcome, $0.delay) = (outcome, delay) }
    }
    func finds(_ finding: Result<WalletFinding, WalletFailure>) { state.withLock { $0.finding = finding } }
    /// Payments wait until `release()`.
    func hold() { state.withLock { $0.isHeld = true } }
    func release() {
      let held = state.withLock { state in
        defer { (state.isHeld, state.held) = (false, []) }
        return state.held
      }
      for waiter in held { waiter.resume() }
    }

    func connect(_ connection: WalletConnection) -> any ZapWallet {
      FixtureWalletLink(wallet: self, key: connection.wallet)
    }

    fileprivate var information: Result<WalletInformation, WalletFailure> { state.withLock { $0.information } }

    fileprivate func pay(_ invoice: ZapInvoice) async -> PaymentOutcome {
      let (delay, isHeld) = state.withLock { state in
        state.paid.append(invoice.bolt11.text)
        return (state.delay, state.isHeld)
      }
      if isHeld { await withCheckedContinuation { waiter in state.withLock { $0.held.append(waiter) } } }
      if delay > .zero { try? await Task.sleep(for: delay) }
      return state.withLock { $0.outcome }((invoice.bolt11.amount ?? 0) / 1_000)
    }

    fileprivate func lookUp(_ payment: ZapPayment) -> Result<WalletFinding, WalletFailure> {
      state.withLock { state in
        state.lookedUp.append(payment.paymentHash)
        return state.finding
      }
    }

    fileprivate func close() { state.withLock { $0.closed += 1 } }
  }

  private final class FixtureWalletLink: ZapWallet {
    let key: PublicKey
    private let wallet: FixtureWallet
    private let isClosed = Mutex(false)

    init(wallet: FixtureWallet, key: PublicKey) { (self.wallet, self.key) = (wallet, key) }

    func information() async throws(WalletFailure) -> WalletInformation { try wallet.information.get() }

    func pay(_ invoice: ZapInvoice) async -> PaymentOutcome {
      if isClosed.withLock({ $0 }) { return .notPaid(.ended) }
      let outcome = await wallet.pay(invoice)
      // As the wallet's connection: nobody hears an answer after it was closed.
      return isClosed.withLock { $0 } ? .unknown(.ended) : outcome
    }

    func lookUp(_ payment: ZapPayment) async throws(WalletFailure) -> WalletFinding {
      try wallet.lookUp(payment).get()
    }

    func close() async {
      isClosed.withLock { $0 = true }
      wallet.close()
    }
  }

  // Zaps others made, with the receipts of the fixture's servers.
  extension FixtureTimeline {
    private static let zapper = FixtureData.fixed(
      SecretKey(nsec: "nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqps52s3re"))

    /// Two zaps of the picture note, which its detail adds up, and who sent them.
    static let zaps: [Event] =
      [profile(of: zapper, name: "Example Zapper")]
      + [2_100, 21].enumerated().compactMap { number, satoshis in
        receipt(
          satoshis, for: picture, to: "author3@example.com", of: picture.pubkey, at: start + 90_000 + Int64(number))
      }

    /// What the account got: one zap for its post and one for itself.
    static func receivedZaps(of account: PublicKey, for post: Event, now: Int64) -> [Event] {
      [
        receipt(
          1_000, "A synthetic comment on a zap, long enough to wrap to a second line of the row.", for: post,
          to: "reader@example.com", of: account, at: now - 95_000),
        receipt(21, to: "reader@example.com", of: account, at: now - 96_000),
      ].compactMap(\.self)
    }

    /// As much as an invoice can name, more often than a number has room for in all.
    static func greatestZaps(of account: PublicKey, for post: Event) -> [Event] {
      (0..<12).compactMap { number in
        receipt(
          900_000_000_000_000, for: post, to: "reader@example.com", of: account, at: start + 90_000 + Int64(number))
      }
    }

    private static func receipt(
      _ satoshis: Int64, _ comment: String = "", for post: Event? = nil, to address: String, of person: PublicKey,
      at time: Int64
    ) -> Event? {
      let receiver = ZapReceiver(
        person, address: FixtureData.fixed(LightningAddress(address)), receiptKey: FixtureZapServers.key.publicKey)
      return try? ZapReceipt.madeUp(
        satoshis: satoshis, comment: comment, for: post, to: receiver, at: time, sender: zapper.sign,
        provider: FixtureZapServers.key.sign)
    }

    private static func profile(of key: SecretKey, name: String) -> Event {
      let draft = EventDraft(kind: 0, content: #"{"name":"\#(name)"}"#, tags: [], createdAt: start)
      return FixtureData.fixed(try? key.sign(draft))
    }
  }
#endif
