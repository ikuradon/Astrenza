import Foundation
import NostrKit
import SyncCore

/// An invoice that is what was asked for. There is no other way to one than through the checks, and nothing else is
/// paid or handed to a wallet app.
public struct ZapInvoice: Hashable, Sendable {
  public enum Refusal: Error, Hashable, Sendable {
    /// The server gave none.
    case server(ZapServiceRefusal)
    case unreadable
    /// One of a test network.
    case otherNetwork
    /// It asks for more or less than was chosen, or for no amount.
    case wrongAmount
    /// It was not made for this zap.
    case wrongDescription
    case expired
  }

  public let bolt11: Bolt11
  /// Where the server says whether it was paid (LUD-21).
  public let verify: URL?

  /// The server's answer to `request`, which was sent as its `rawJSONString`, for `amount` millisatoshis.
  public init(answer: Data, amount: Int64, request: Event, now: Int64) throws(Refusal) {
    let read: Answer
    do { read = try ServerAnswer.read(Answer.self, from: answer) } catch { throw .server(error) }
    let bolt11: Bolt11
    do { bolt11 = try Bolt11(read.pr) } catch { throw error == .otherNetwork ? .otherNetwork : .unreadable }
    guard bolt11.amount == amount else { throw .wrongAmount }
    guard bolt11.descriptionHash == Digest.sha256(request.rawJSON) else { throw .wrongDescription }
    guard bolt11.expiresAt > now else { throw .expired }
    self.bolt11 = bolt11
    verify = read.verify.flatMap(URL.init(string:)).flatMap(PublicURL.loadable)
  }

  /// Whether the answer of a `verify` address proves that the invoice with `paymentHash` was paid: the server's word
  /// counts only with the preimage, which nobody has before.
  public static func isPaid(verification: Data, paymentHash: String) -> Bool {
    guard let answer = try? JSONDecoder().decode(Verification.self, from: verification), answer.settled else {
      return false
    }
    return isPreimage(answer.preimage, of: paymentHash)
  }

  public static func isPreimage(_ preimage: String?, of paymentHash: String) -> Bool {
    guard let bytes = preimage.flatMap({ Hex.decode($0.lowercased()) }), bytes.count == 32 else { return false }
    return Digest.sha256(bytes) == paymentHash
  }
}

private struct Answer: Decodable {
  let pr: String
  let verify: String?

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    pr = try container.decode(String.self, forKey: .pr)
    verify = try? container.decode(String.self, forKey: .verify)
  }

  private enum CodingKeys: String, CodingKey {
    case pr, verify
  }
}

private struct Verification: Decodable {
  let settled: Bool
  let preimage: String?
}
