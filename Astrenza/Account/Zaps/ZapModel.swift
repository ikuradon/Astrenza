import Compose
import Foundation
import NostrCrypto
import NostrKit
import Observation
import ZapCore
import Zaps

/// The zap sheet (docs/spec.md, "Zaps"): finds the person's lightning address, takes the amount and the comment, and on
/// the tap on Zap gets an invoice for exactly that. The connected wallet pays it, or without one it is handed over.
@MainActor @Observable
final class ZapModel {
  enum Stage: Hashable {
    /// For the person's address, and for what its server takes.
    case looking
    case noAddress
    case form
    /// The request is being signed and the invoice made. Nothing is paid yet, and closing the sheet ends it.
    case making
    /// The wallet was asked.
    case paying
    /// Without a wallet.
    case invoice(ZapInvoice)
    case ended(ZapEnd)
  }

  let subject: ZapSubject
  @ObservationIgnored let writer: AccountWriter
  private(set) var stage = Stage.looking
  private(set) var person = ZapPerson()
  /// Why the last try paid nothing.
  private(set) var problem: ZapProblem?
  /// An amount above the limit, which the user is asked about.
  var asking: ZapOrder?
  /// What was tapped for, once it was.
  private(set) var order: ZapOrder?
  var chosen: Int64
  /// The field for an amount of one's own; it counts while something is in it.
  var typed = "" { didSet { if typed != oldValue { problem = nil } } }
  var comment = ""
  private var service: ZapService?
  @ObservationIgnored private var opening: Task<Void, Never>?
  @ObservationIgnored private var work: Task<Void, Never>?
  /// The payment this sheet says the end of, by its hash.
  @ObservationIgnored private var asked: String?
  /// Set by the tap on Cancel itself, or by whatever else closed the sheet: from then on no wallet is asked.
  @ObservationIgnored private var isCancelled = false

  /// In satoshis.
  static let amounts: [Int64] = [21, 100, 500, 1_000, 5_000]

  init(writer: AccountWriter, subject: ZapSubject) {
    (self.writer, self.subject) = (writer, subject)
    chosen = subject.satoshis ?? Self.amounts[0]
  }

  private var servers: any ZapAddressServers { writer.backend.zaps.servers }

  var name: String { person.name(of: subject.person) }

  // MARK: - Opening

  /// Once, however often the sheet comes back from under another one, and to its end: a second look on the way would put
  /// the form back while a zap is being made.
  func open() async {
    writer.zapSheet = self
    if opening == nil { opening = Task { await look() } }
    await opening?.value
  }

  private func look() async {
    person = await writer.zapPerson(subject)
    // One that may have been paid already: it is not made again.
    if let open = writer.wallet.payment(to: subject.person, for: subject.post) {
      (asked, stage) = (open.id, .ended(.unknown(open)))
      return
    }
    await writer.askForZapPerson(subject.person)
    // The last time it changes: what the sheet shows from here on is where the money goes.
    person = await writer.zapPerson(subject)
    guard person.address != nil else {
      stage = .noAddress
      return
    }
    await readService()
  }

  /// The server gave no answer, and is asked again.
  func askServer() async {
    if isServerMissing { await readService() }
  }

  /// What the server of the address takes.
  private func readService() async {
    guard let address = person.address else { return }
    (stage, problem) = (.looking, nil)
    do throws(ZapServerFailure) {
      service = try await servers.service(of: address)
    } catch {
      problem = .server(error, address: address.text)
    }
    stage = .form
    if let service, !service.satoshis.contains(chosen) {
      chosen = Self.amounts.first(where: service.satoshis.contains) ?? chosen
    }
  }

  /// Nothing can be zapped until the server answered.
  var isServerMissing: Bool { stage == .form && service == nil }

  /// Why there is nowhere to send a zap. Without the profile nobody knows: with "My relays only" no other relay was asked
  /// for it, and it may well name an address.
  func missingAddress(ownRelaysOnly: Bool) -> String {
    if ownRelaysOnly, person.profile == nil {
      return String(
        localized: """
          The profile of \(name) was not found, so there is nowhere to send a zap. Only your own relays were asked.
          """)
    }
    return String(localized: "\(name) has no lightning address in their profile, so there is nowhere to send a zap.")
  }

  // MARK: - The form

  /// Nil for what is no whole number.
  var satoshis: Int64? { typed.isEmpty ? chosen : Self.number(typed) }

  /// In whatever digits the keyboard has. A point or a comma is no part of a number of satoshis, and is not guessed at.
  static func number(_ text: String) -> Int64? {
    let text = text.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, text.count <= 15 else { return nil }
    var number: Int64 = 0
    for character in text {
      guard let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
      number = number * 10 + Int64(digit)
    }
    return number
  }

  func takes(_ satoshis: Int64) -> Bool { service?.satoshis.contains(satoshis) ?? false }

  /// What is wrong with the amount or the comment.
  var hint: String? {
    guard let service else { return nil }
    let length = comment.unicodeScalars.count
    if length > EventDraft.zapCommentLimit {
      return String(localized: "The comment is \(length - EventDraft.zapCommentLimit) characters too long.")
    }
    guard let satoshis else { return String(localized: "The amount is a whole number of sats.") }
    guard !takes(satoshis) else { return nil }
    let range = service.satoshis
    guard let least = range.first, let most = range.last else {
      return String(localized: "This address takes no whole number of sats.")
    }
    return String(localized: "This address takes from \(ZapText.sats(least)) to \(ZapText.sats(most)).")
  }

  var canZap: Bool { stage == .form && service != nil && hint == nil && !isCancelled }

  // MARK: - Zapping

  /// The tap on Zap, whose button says the amount and the person.
  func zap() {
    guard canZap, asking == nil, let satoshis else { return }
    guard let target = target else {
      problem = .writing(.notStored)
      return
    }
    let order = ZapOrder(
      target, satoshis: satoshis, comment: comment.trimmingCharacters(in: .whitespacesAndNewlines))
    if writer.wallet.connected != nil, satoshis > writer.wallet.limit { asking = order } else { start(order) }
  }

  private var target: ZapTarget? {
    guard subject.post != nil else { return ZapTarget(subject.person) }
    guard let post = person.post, post.pubkey == subject.person else { return nil }
    return ZapTarget(post: post)
  }

  /// The user said yes to an amount above the limit.
  func confirm(_ order: ZapOrder) {
    asking = nil
    start(order)
  }

  private func start(_ order: ZapOrder) {
    guard stage == .form, !isCancelled, let service, let address = person.address else { return }
    (stage, problem, self.order) = (.making, nil, order)
    let pays = writer.wallet.connected != nil
    work = Task {
      do throws(ZapProblem) {
        let invoice = try await invoice(for: order, from: service, of: address)
        // Cancel was tapped, or the sheet closed: nothing is paid.
        if isCancelled {
          stage = .form
          return
        }
        guard pays else {
          stage = .invoice(invoice)
          return
        }
        (stage, asked) = (.paying, invoice.bolt11.paymentHash)
        ended(await writer.wallet.pay(invoice, for: order, now: writer.clock()))
      } catch {
        stage = .form
        if !isCancelled { problem = error }
      }
    }
  }

  private func invoice(
    for order: ZapOrder, from service: ZapService, of address: LightningAddress
  ) async throws(ZapProblem) -> ZapInvoice {
    let request: Event
    do { request = try await writer.zapRequest(order, to: address) } catch { throw .writing(error) }
    do {
      return try await servers.invoice(for: request, amount: order.amount, from: service, of: address) {
        Int64(Date.now.timeIntervalSince1970)
      }
    } catch { throw .server(error, address: address.text) }
  }

  /// What is proved not to be paid goes back to the form, to be tried again.
  private func ended(_ end: ZapEnd) {
    if case .notPaid(let problem) = end { (stage, self.problem) = (.form, problem) } else { stage = .ended(end) }
  }

  /// Whether this sheet says what becomes of the payment. One that is closing says nothing any more.
  func shows(_ payment: ZapPayment) -> Bool {
    asked == payment.id && !isCancelled && writer.zapping == subject
  }

  /// The tap on Cancel or Close. What has not reached the wallet ends here, before the sheet begins to close: an invoice
  /// that comes while it does is not paid.
  func close() {
    cancel()
    writer.zapping = nil
  }

  /// Whatever closed the sheet. A payment goes on.
  func cancel() {
    isCancelled = true
    if stage == .making { work?.cancel() }
  }

  // MARK: - After the tap

  /// How the zap ended, as far as is known now: the wallet may have said it since.
  var end: ZapEnd? {
    guard case .ended(let end) = stage else { return nil }
    guard case .unknown(let payment) = end else { return end }
    return writer.wallet.ends[payment.id] ?? end
  }

  /// The user looked in the wallet, or knows that nothing was paid: the form again.
  func startAgain() async {
    guard case .ended(let end) = stage else { return }
    if case .unknown(let payment) = end { writer.wallet.forget(payment) }
    (stage, problem, order, asked) = (.looking, nil, nil, nil)
    if service == nil { await look() } else { stage = .form }
  }

  /// The user is back from the wallet app: some servers prove that the invoice was paid.
  func checkInvoice() async {
    guard case .invoice(let invoice) = stage, let address = invoice.verify else { return }
    let isPaid = await servers.provesPaid(invoice.bolt11.paymentHash, at: address)
    if isPaid, stage == .invoice(invoice) { stage = .ended(.paid) }
  }
}
