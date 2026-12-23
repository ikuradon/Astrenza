import Foundation
import NostrCrypto
import NostrKit
import SyncCore

/// Why an address server gives no invoice, as far as its answers say.
public enum ZapServiceRefusal: Error, Hashable, Sendable {
  /// No answer this app can read.
  case unreadable
  /// The server says no, perhaps with its reason, on one line.
  case refused(String?)
  /// It takes payments, but signs no receipts for zaps.
  case takesNoZaps
  /// It wants to know who pays (LUD-18), which nobody was asked here.
  case wantsPayerData
}

/// What an address server says of one person (LUD-06, with NIP-57's fields): where an invoice comes from, from how much
/// to how much, and which key signs the receipts.
public struct ZapService: Hashable, Sendable {
  public let callback: URL
  /// In millisatoshis.
  public let minimum: Int64
  public let maximum: Int64
  public let receiptKey: PublicKey

  /// The server's first answer.
  public init(document: Data) throws(ZapServiceRefusal) {
    let answer = try ServerAnswer.read(Document.self, from: document)
    guard answer.tag == "payRequest", let callback = answer.callback.flatMap(URL.init(string:)),
      let callback = PublicURL.loadable(callback), let minimum = answer.minSendable?.value,
      let maximum = answer.maxSendable?.value, maximum >= 1, minimum <= maximum
    else { throw .unreadable }
    guard answer.allowsNostr, let key = answer.nostrPubkey.flatMap({ PublicKey(hex: $0.lowercased()) }) else {
      throw .takesNoZaps
    }
    guard !answer.payerData.values.contains(where: \.isMandatory) else { throw .wantsPayerData }
    (self.callback, self.minimum, self.maximum, receiptKey) = (callback, max(minimum, 1), maximum, key)
  }

  /// In whole satoshis; empty when no whole number of them is taken.
  public var satoshis: Range<Int64> {
    let lowest = (minimum - 1) / 1_000 + 1
    let highest = maximum / 1_000
    return lowest <= highest ? lowest..<(highest + 1) : 0..<0
  }

  /// The address that answers with an invoice of `amount` millisatoshis for `request` (NIP-57, Appendix B).
  public func invoiceURL(amount: Int64, request: Event, address: LightningAddress) -> URL? {
    guard var components = URLComponents(url: callback, resolvingAgainstBaseURL: false) else { return nil }
    let added = [("amount", String(amount)), ("nostr", request.rawJSONString), ("lnurl", address.lnurl)]
      .map { "\($0)=\(Self.escaped($1))" }.joined(separator: "&")
    let own = components.percentEncodedQuery.flatMap { $0.isEmpty ? nil : $0 + "&" } ?? ""
    components.percentEncodedQuery = own + added
    components.fragment = nil
    return components.url
  }

  /// Everything but RFC 3986's unreserved characters is escaped: a server hashes what it reads out of the query, and one
  /// that takes a `+` for a space would sign another text.
  private static func escaped(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  private static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

private struct Document: Decodable {
  let tag: String?
  let callback: String?
  let minSendable: SaturatingNumber?
  let maxSendable: SaturatingNumber?
  let allowsNostr: Bool
  let nostrPubkey: String?
  let payerData: [String: PayerField]

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    tag = try? container.decode(String.self, forKey: .tag)
    callback = try? container.decode(String.self, forKey: .callback)
    minSendable = try? container.decode(SaturatingNumber.self, forKey: .minSendable)
    maxSendable = try? container.decode(SaturatingNumber.self, forKey: .maxSendable)
    allowsNostr = (try? container.decode(Bool.self, forKey: .allowsNostr)) ?? false
    nostrPubkey = try? container.decode(String.self, forKey: .nostrPubkey)
    payerData = (try? container.decode([String: PayerField].self, forKey: .payerData)) ?? [:]
  }

  private enum CodingKeys: String, CodingKey {
    case tag, callback, minSendable, maxSendable, allowsNostr, nostrPubkey, payerData
  }
}

private struct PayerField: Decodable {
  let isMandatory: Bool

  init(from decoder: any Decoder) throws {
    let container = try? decoder.container(keyedBy: CodingKeys.self)
    isMandatory = (try? container?.decode(Bool.self, forKey: .mandatory)) ?? false
  }

  private enum CodingKeys: String, CodingKey {
    case mandatory
  }
}

/// A whole number out of an untrusted answer, however it is written: one too large is the largest.
private struct SaturatingNumber: Decodable {
  let value: Int64

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let whole = try? container.decode(Int64.self) {
      value = whole
    } else {
      let number = try container.decode(Double.self)
      value = number.isNaN ? 0 : Int64(exactly: number.rounded(.towardZero)) ?? (number < 0 ? .min : .max)
    }
  }
}

/// What every answer of an address server has in common: it may be an error with the server's own words.
enum ServerAnswer {
  static func read<Answer: Decodable>(
    _ type: Answer.Type, from data: Data
  ) throws(ZapServiceRefusal) -> Answer {
    if let status = try? JSONDecoder().decode(Status.self, from: data), status.status?.uppercased() == "ERROR" {
      throw .refused(ShownText.line(status.reason ?? ""))
    }
    guard let answer = try? JSONDecoder().decode(type, from: data) else { throw .unreadable }
    return answer
  }

  private struct Status: Decodable {
    let status: String?
    let reason: String?
  }
}
