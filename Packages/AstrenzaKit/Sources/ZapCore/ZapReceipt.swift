import NostrCrypto
import NostrKit

/// A zap as its receipt tells it (NIP-57, kind 9735): who paid whom how much, with which words, for which post. It is
/// the receiver's address server that says so; what the receipt says counts only once `counts(for:)` holds.
public struct ZapReceipt: Hashable, Sendable {
  public static let kind = 9_735
  /// The signed wish to zap (kind 9734), which goes to the address server and to no relay.
  public static let requestKind = 9_734

  public let id: EventID
  /// Who signed the receipt.
  public let provider: PublicKey
  /// Who asked for the zap.
  public let sender: PublicKey
  public let recipient: PublicKey
  /// The post it is for; nil for one to the person.
  public let post: EventID?
  /// In millisatoshis.
  public let amount: Int64
  public let comment: String
  /// One payment is one zap, however many receipts tell of it.
  public let paymentHash: String
  /// When its invoice was made: no receipt for the payment is older.
  public let invoicedAt: Int64
  private let request: Event

  public var satoshis: Int64 { amount / 1_000 }

  /// Everything of a receipt that needs no more than itself: the request in it is one, it is what the invoice was made
  /// for and asks for the same amount, and both name the same person and post. No signature is checked here.
  public init?(_ event: Event) {
    guard event.kind == Self.kind, let description = event.only("description"),
      let request = try? Event(json: description), request.kind == Self.requestKind,
      let invoice = event.only("bolt11").flatMap({ try? Bolt11($0) }), let amount = invoice.amount, amount > 0,
      invoice.descriptionHash == Digest.sha256(description.utf8),
      let person = request.only("p"), let recipient = PublicKey(hex: person), event.only("p") == person,
      request.isWhole(signedFor: event.pubkey, amount: amount)
    else { return nil }
    let posts = request.tags(named: "e")
    guard posts.count <= 1, event.tags(named: "e").first?.value == posts.first?.value else { return nil }
    if let post = posts.first {
      guard let id = post.value.flatMap(EventID.init(hex:)) else { return nil }
      self.post = id
    } else {
      post = nil
    }
    (id, provider, sender, self.recipient) = (event.id, event.pubkey, request.pubkey, recipient)
    (self.amount, comment, self.request) = (amount, request.content, request)
    (paymentHash, invoicedAt) = (invoice.paymentHash, invoice.createdAt)
  }

  /// The rest of NIP-57's Appendix F, with what only the receiver's address says: its server signed the receipt with the
  /// key it names; the request is for that address, when it names one, and is signed by who it says it is from. The
  /// receipt's own signature was verified when it came.
  public func counts(for receiver: ZapReceiver) -> Bool {
    guard recipient == receiver.person, provider == receiver.receiptKey else { return false }
    if let page = request.tags(named: "lnurl").first {
      guard let named = page.value.flatMap({ LightningAddress($0) }), named.isSamePage(as: receiver.address) else {
        return false
      }
    }
    return EventVerifier.verify(request).isValid
  }
}

/// What makes the receipts of one person count: the address in their profile, and the key its server signs with.
public struct ZapReceiver: Hashable, Sendable {
  public let person: PublicKey
  public let address: LightningAddress
  public let receiptKey: PublicKey

  public init(_ person: PublicKey, address: LightningAddress, receiptKey: PublicKey) {
    (self.person, self.address, self.receiptKey) = (person, address, receiptKey)
  }
}

/// What a post got, from receipts that count.
public struct ZapTotal: Hashable, Sendable {
  /// In millisatoshis.
  public private(set) var amount: Int64 = 0
  public private(set) var count = 0
  /// Who sent it, and how much of it.
  public private(set) var senders: [PublicKey: Int64] = [:]

  public init(_ receipts: [ZapReceipt]) {
    var seen: Set<String> = []
    for receipt in receipts where seen.insert(receipt.paymentHash).inserted {
      amount = Self.sum(amount, receipt.amount)
      senders[receipt.sender] = Self.sum(senders[receipt.sender, default: 0], receipt.amount)
      count += 1
    }
  }

  private static func sum(_ one: Int64, _ other: Int64) -> Int64 {
    let (sum, overflow) = one.addingReportingOverflow(other)
    return overflow ? .max : sum
  }

  public var satoshis: Int64 { amount / 1_000 }
}

extension Event {
  /// The value of the one tag of this name; nil without one, and with several.
  fileprivate func only(_ name: String) -> String? {
    let tags = tags(named: name)
    return tags.count == 1 ? tags[0].value : nil
  }

  /// What Appendix D asks of a request beside its person and its post.
  fileprivate func isWhole(signedFor provider: PublicKey, amount: Int64) -> Bool {
    let (amounts, providers) = (tags(named: "amount"), tags(named: "P"))
    return amounts.count <= 1 && amounts.allSatisfy { $0.value == String(amount) }
      && providers.count <= 1 && providers.allSatisfy { $0.value == provider.hex }
      && tags(named: "lnurl").count <= 1
      && tags(named: "a").allSatisfy { $0.value.flatMap(EventCoordinate.init) != nil }
  }
}
