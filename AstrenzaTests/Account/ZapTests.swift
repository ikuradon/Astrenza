import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing
import TimelineSources
import WalletCore
import ZapCore
import Zaps

@testable import Astrenza

/// Zapping (docs/spec.md, "Zaps"): what a tap on Zap pays, and that nothing else ever does. The wallet and the address
/// servers are fakes in memory, and no invoice here can be paid.
@MainActor @Suite(.hangCap)
struct ZapTests {
  nonisolated static let mine = TestSigner(label: "zap-me")
  nonisolated static let me = mine.publicKey
  static let alice = TestSigner(label: "zap-alice")
  static let profile = alice.sign(
    createdAt: 1_700_000_000, kind: 0, content: #"{"name":"Alice","lud16":"alice@example.com"}"#)
  static let post = alice.sign(createdAt: 1_700_000_001, kind: 1, content: "a post")

  let backend = FakeBackend()
  let sync = FakeSync()
  var wallet: FixtureWallet { backend.fixtureZaps.wallet }
  var servers: FixtureZapServers { backend.fixtureZaps.servers }
  var book: ZapBook { ZapBook(records: backend.fixtureZaps.records, account: Self.me) }

  init() throws {
    backend.timelineStore = FixtureEventStore([Self.profile, Self.post])
    try backend.keys.save(Self.mine.accountKey, for: Self.me)
  }

  /// A launch of the app: whatever an earlier one kept is there.
  func launch() async -> AccountWriter {
    let writer = AccountWriter(account: Self.me, activity: OwnActivityModel(account: Self.me), backend: backend)
    await writer.attach(sync)
    return writer
  }

  func launchWithWallet() async throws -> AccountWriter {
    try backend.zaps.connections.save(WalletConnection(FixtureWallet.address), for: Self.me)
    return await launch()
  }

  func sheet(_ writer: AccountWriter) async -> ZapModel {
    let subject = ZapSubject(person: Self.alice.publicKey, post: Self.post.id)
    writer.zap(subject.person, for: subject.post)
    let model = ZapModel(writer: writer, subject: subject)
    await model.open()
    return model
  }

  /// Whose payment the wallet did not answer.
  func unanswered() async throws -> (AccountWriter, ZapModel) {
    wallet.ends { _ in .unknown(.silent) }
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.zap()
    await eventually { if case .ended = model.stage { true } else { false } }
    return (writer, model)
  }

  // MARK: Once, and only what was tapped

  @Test func aTapPaysOnceWhatItShowed() async throws {
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    #expect(model.name == "Alice" && model.person.address?.text == "alice@example.com" && model.satoshis == 21)
    #expect(wallet.paid.isEmpty && servers.requests.isEmpty)
    (model.chosen, model.comment) = (100, " Thank you ")
    model.zap()
    model.zap()
    // Too late for this zap.
    (model.chosen, model.comment) = (500, "")
    await eventually { model.end == .paid }
    model.zap()

    #expect(try wallet.paid.map { try Bolt11($0).amount } == [100_000])
    let request = try #require(servers.requests.first)
    #expect(servers.requests.count == 1 && request.kind == 9_734 && request.pubkey == Self.me)
    #expect(request.content == "Thank you" && request.tags(named: "amount").map(\.value) == ["100000"])
    #expect(request.tags(named: "p").map(\.value) == [Self.alice.publicKey.hex])
    #expect(request.tags(named: "e").map(\.value) == [Self.post.id.hex])
    #expect(await sync.published.isEmpty, "the wish to zap is for the address server only")
    #expect(try book.payments().isEmpty)
  }

  @Test func anAmountAboveTheLimitIsAskedAboutOnceMore() async throws {
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.typed = "1001"
    model.zap()
    let order = try #require(model.asking)
    #expect(order.satoshis == 1_001 && servers.requests.isEmpty)
    model.asking = nil
    #expect(model.stage == .form && wallet.paid.isEmpty)
    model.zap()
    model.confirm(order)
    await eventually { model.end == .paid }
    #expect(wallet.paid.count == 1)

    // The limit is kept, and at zero every zap is asked about.
    #expect(writer.wallet.setLimit(0))
    let next = await launch()
    let small = await sheet(next)
    small.zap()
    #expect(next.wallet.limit == 0 && small.asking?.satoshis == 21)
  }

  @Test func aSheetClosedBeforeTheWalletWasAskedPaysNothing() async throws {
    servers.hold()
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.zap()
    await eventually { servers.isHolding }
    writer.zapSheetClosed()
    servers.release()
    await eventually { model.stage == .form }
    #expect(wallet.paid.isEmpty && writer.wallet.payments.isEmpty && writer.problem == nil)
  }

  /// The tap on Cancel is the last word, though the sheet takes a while to close: an invoice that comes meanwhile is not
  /// paid, and no other tap in the closing sheet starts anything.
  @Test func nothingIsPaidAfterTheTapOnCancel() async throws {
    servers.hold()
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.typed = "5000"
    model.zap()
    let order = try #require(model.asking)
    model.confirm(order)
    await eventually { servers.isHolding }
    model.close()
    #expect(writer.zapping == nil, "the sheet closes")
    servers.release()
    await eventually { model.stage != .making }
    model.zap()
    model.confirm(order)
    #expect(model.stage == .form && wallet.paid.isEmpty && writer.wallet.payments.isEmpty)
    writer.zapSheetClosed()
    #expect(writer.problem == nil)
  }

  /// The payment is written down before the wallet hears of it, or it does not hear of it.
  @Test func whatCannotBeWrittenDownIsNotPaid() async throws {
    backend.failZapRecords = true
    let model = await sheet(try await launchWithWallet())
    model.zap()
    await eventually { model.problem != nil }
    #expect(model.problem == .notKept && model.stage == .form && wallet.paid.isEmpty)
  }

  // MARK: An end nobody knows

  /// The sheet says so instead of offering another zap, at this launch and the next; the wallet is asked what became of
  /// the payment and never to pay again.
  @Test func aPaymentWithoutAnAnswerIsLookedUpAndNotPaidAgain() async throws {
    let (_, model) = try await unanswered()
    let payment = try #require(try book.payments().first)
    #expect(model.end == .unknown(payment) && payment.satoshis == 21 && payment.post == Self.post.id)
    model.zap()

    let writer = await launch()
    let next = await sheet(writer)
    #expect(next.end == .unknown(payment))
    next.zap()
    await eventually { writer.wallet.words[payment.id] == .onItsWay }
    wallet.finds(.success(.notFound))
    await writer.wallet.check(payment)
    #expect(writer.wallet.payments == [payment], "not every wallet finds what it paid")
    wallet.finds(.success(.paid))
    await writer.wallet.check(payment)
    #expect(next.end == .paid && writer.wallet.payments.isEmpty)
    #expect(try book.payments().isEmpty)
    #expect(wallet.paid.count == 1)
  }

  /// The app ends, or the account is left, while the wallet pays.
  @Test func aPaymentThatWasCutOffIsFoundAtTheNextLaunch() async throws {
    wallet.hold()
    let first = try await launchWithWallet()
    await sheet(first).zap()
    await eventually { wallet.isHolding }
    let payment = try #require(try book.payments().first)
    await first.wallet.close()
    wallet.release()

    wallet.finds(.success(.open))
    let next = await launch()
    #expect(next.wallet.payments == [payment])
    await eventually { next.wallet.words[payment.id] == .onItsWay }
    wallet.finds(.success(.failed))
    await next.wallet.check(payment)
    #expect(next.wallet.payments.isEmpty)
    // The wallet's word proves nothing here either: the user is told to look there.
    #expect(next.wallet.ends[payment.id] == .failed(.refused("PAYMENT_FAILED", nil)))
    await eventually { next.problem?.message.contains("Look in your wallet before you zap again.") == true }
    #expect(wallet.paid.count == 1 && wallet.lookedUp.contains(payment.paymentHash))
  }

  /// "Failed" may only mean that it took too long: the money may have moved all the same.
  @Test(arguments: [
    Result<WalletFinding, WalletFailure>.success(.paid), .success(.notFound), .success(.failed), .success(.open),
    .failure(WalletFailure(.refused("RATE_LIMITED", nil), mayHaveArrived: true)),
  ])
  func aFailureTheWalletReportsIsLookedUp(finding: Result<WalletFinding, WalletFailure>) async throws {
    let reason = WalletFailure.Reason.refused("PAYMENT_FAILED", "no route")
    wallet.ends { _ in .failed(reason) }
    wallet.finds(finding)
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.zap()
    switch finding {
    case .success(.paid): await eventually { model.end == .paid }
    case .success(.open), .failure:
      await eventually { if case .unknown = model.end { true } else { false } }
      #expect(writer.wallet.payments.count == 1)
    case .success(.notFound), .success(.failed):
      // It proves nothing, said twice either, so the form does not just come back.
      await eventually { model.stage != .making && model.stage != .paying }
      #expect(model.end == .failed(reason) && !model.canZap && writer.wallet.payments.isEmpty)
      await model.startAgain()
      #expect(model.canZap)
    }
    #expect(wallet.paid.count == 1)
  }

  /// The wallet says "paid" without a proof: it is asked at once, and what it says then counts.
  @Test func aPaymentWithoutAProofIsLookedUpAtOnce() async throws {
    wallet.ends { _ in .unknown(.unproven) }
    wallet.finds(.success(.paid))
    let model = await sheet(try await launchWithWallet())
    model.zap()
    await eventually { if case .ended = model.stage { true } else { false } }
    #expect(model.stage == .ended(.paid) && wallet.lookedUp.count == 1 && wallet.paid.count == 1)
  }

  /// However it ends: the sheet that asked for it is closed, and may still be closing.
  @Test(arguments: [PaymentOutcome.paid, .notPaid(.refused("INSUFFICIENT_BALANCE", nil))])
  func aPaymentThatEndsAfterTheSheetClosedIsTold(outcome: PaymentOutcome) async throws {
    wallet.ends { _ in outcome }
    wallet.hold()
    let writer = try await launchWithWallet()
    let model = await sheet(writer)
    model.zap()
    await eventually { wallet.isHolding }
    model.close()
    wallet.release()
    await eventually { writer.untold != nil }
    #expect(writer.problem == nil, "no alert shows over a sheet that is closing")
    writer.zapSheetClosed()
    let end: ZapEnd = outcome == .paid ? .paid : .notPaid(.wallet(.refused("INSUFFICIENT_BALANCE", nil)))
    #expect(writer.problem == .zap(ZapNews(satoshis: 21, name: "Alice", end: end)))
    #expect(writer.wallet.payments.isEmpty && wallet.paid.count == 1)
  }

}

/// Without a wallet and without an address, and the wallet's secret.
extension ZapTests {
  @Test func withoutAWalletTheInvoiceIsHandedOver() async throws {
    let model = await sheet(await launch())
    model.typed = "5000"
    model.zap()
    await eventually { if case .invoice = model.stage { true } else { false } }
    guard case .invoice(let invoice) = model.stage else { return }
    #expect(invoice.bolt11.amount == 5_000_000 && wallet.paid.isEmpty)
    #expect(try book.payments().isEmpty)
    await model.checkInvoice()
    #expect(model.stage == .invoice(invoice))
    servers.prove(invoice.bolt11.paymentHash)
    await model.checkInvoice()
    #expect(model.end == .paid)
  }

  @Test func thereIsNoZapWithoutAnAddressOrAnAnswerFromIt() async throws {
    let writer = try await launchWithWallet()
    let bob = TestSigner(label: "zap-bob")
    let without = ZapModel(writer: writer, subject: ZapSubject(person: bob.publicKey, post: nil))
    await without.open()
    #expect(without.stage == .noAddress && !without.canZap)
    #expect(without.missingAddress(ownRelaysOnly: true).hasSuffix("Only your own relays were asked."))
    #expect(without.missingAddress(ownRelaysOnly: false).contains("no lightning address"))

    servers.fail(with: .unreachable)
    let model = await sheet(writer)
    model.zap()
    writer.zapping = nil
    #expect(model.isServerMissing && model.problem == .server(.unreachable, address: "alice@example.com"))
    servers.fail(with: nil)
    await model.askServer()
    #expect(model.canZap)
    // Neither a guess at what was meant nor more than the server takes.
    for typed in ["1.000", "-5", "0", "999999999999"] {
      model.typed = typed
      model.zap()
    }
    #expect(model.stage == .form && model.asking == nil && wallet.paid.isEmpty)

    writer.zap(Self.me)
    #expect(writer.zapping == nil)
    try await writer.removeKey()
    writer.zap(Self.alice.publicKey, for: Self.post.id)
    #expect(writer.zapping == nil && writer.problem == .readOnly)
  }

  // MARK: The wallet's secret

  /// It is in the Keychain only: not in the store, not in what the screens say, and gone with the wallet.
  @Test func theWalletsSecretIsKeptApartAndForgotten() async throws {
    let writer = await launch()
    let damaged = String(FixtureWallet.address.dropLast(3)) + "zzz"
    let refusal = try #require(await writer.wallet.connect(damaged))
    #expect(!refusal.contains(FixtureWallet.secret.prefix(20)) && writer.wallet.connected == nil)
    wallet.informs(.success(WalletInformation(name: "Test", isTestNetwork: true, mayPay: true)))
    #expect(await writer.wallet.connect(FixtureWallet.address) != nil)
    #expect(try backend.zaps.connections.connection(for: Self.me) == nil)

    wallet.informs(.success(WalletInformation(name: "Example Wallet", isTestNetwork: false, mayPay: true)))
    #expect(await writer.wallet.connect(FixtureWallet.address) == nil)
    #expect(writer.wallet.connected?.name == "Example Wallet")
    #expect(writer.wallet.connected?.relays.map(\.shownHost) == ["relay.example.com"])
    wallet.ends { _ in .unknown(.silent) }
    let model = await sheet(writer)
    model.zap()
    await eventually { if case .ended = model.stage { true } else { false } }
    let kept = backend.fixtureZaps.records.all(of: Self.me).values.compactMap { String(bytes: $0, encoding: .utf8) }
    #expect(!kept.isEmpty && kept.allSatisfy { !$0.contains(FixtureWallet.secret) })

    try writer.wallet.disconnect()
    #expect(writer.wallet.connected == nil)
    #expect(try backend.zaps.connections.connection(for: Self.me) == nil)
    #expect(await launch().wallet.connected == nil)
  }
}
