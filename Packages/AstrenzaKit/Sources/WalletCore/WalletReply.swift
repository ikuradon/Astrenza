import Foundation
import ZapCore

/// A wallet's answer as it arrives, decrypted.
struct WalletReply: Decodable {
  private let resultType: String?
  private let error: Failure?
  private let result: Values?

  init?(_ text: String) {
    guard let reply = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
    self = reply
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    resultType = try? container.decode(String.self, forKey: .resultType)
    // Whatever else stands there is an error too, only one without a code.
    let hasError = container.contains(.error) && (try? container.decodeNil(forKey: .error)) != true
    error = hasError ? (try? container.decode(Failure.self, forKey: .error)) ?? Failure() : nil
    result = try? container.decode(Values.self, forKey: .result)
  }

  /// The answer to `call`; nil when it is none.
  func answer(to call: WalletCall) -> Result<WalletAnswer, WalletFailure.Reason>? {
    if let error {
      if case .lookUp = call, error.code == "NOT_FOUND" { return .success(.found(.notFound)) }
      return .failure(.refused(error.code ?? "", error.message.flatMap { ShownText.line($0) }))
    }
    guard let result, resultType == nil || resultType == call.method else { return nil }
    switch call {
    case .information: return .success(.information(result.information))
    case .pay(let invoice):
      let isProved = ZapInvoice.isPreimage(result.preimage, of: invoice.bolt11.paymentHash)
      return isProved ? .success(.paid) : .failure(.unproven)
    case .lookUp(let payment): return result.finding(of: payment).map { .success(.found($0)) }
    }
  }

  private enum CodingKeys: String, CodingKey {
    case resultType = "result_type"
    case error, result
  }
}

private struct Failure: Decodable {
  var code: String?
  var message: String?
}

/// What the results name, each only when it is what it should be.
private struct Values: Decodable {
  let alias: String?
  let network: String?
  let methods: [String]?
  let type: String?
  let state: String?
  let preimage: String?
  let paymentHash: String?
  let settledAt: Double?

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    func text(_ key: CodingKeys) -> String? { try? container.decode(String.self, forKey: key) }
    (alias, network, type, state) = (text(.alias), text(.network), text(.type), text(.state))
    (preimage, paymentHash) = (text(.preimage), text(.paymentHash))
    methods = try? container.decode([String].self, forKey: .methods)
    settledAt = try? container.decode(Double.self, forKey: .settledAt)
  }

  private enum CodingKeys: String, CodingKey {
    case alias, network, methods, type, state, preimage
    case paymentHash = "payment_hash"
    case settledAt = "settled_at"
  }

  var information: WalletInformation {
    WalletInformation(
      name: alias.flatMap { ShownText.line($0, limit: 60) },
      isTestNetwork: ["testnet", "signet", "regtest"].contains(network?.lowercased()),
      mayPay: methods.map { $0.contains("pay_invoice") } ?? true)
  }

  /// Paid is what the wallet calls settled, and failed only what it calls so: every other word leaves it open. Without
  /// one the preimage tells, but not from the wallet that made the invoice: it had it before anybody paid.
  func finding(of payment: ZapPayment) -> WalletFinding? {
    guard paymentHash == nil || paymentHash?.lowercased() == payment.paymentHash else { return nil }
    switch state?.lowercased() {
    case "settled": return .paid
    case "failed": return type == "incoming" ? .open : .failed
    case nil:
      let isProved = type != "incoming" && ZapInvoice.isPreimage(preimage, of: payment.paymentHash)
      return (settledAt ?? 0) > 0 || isProved ? .paid : .open
    default: return .open
    }
  }
}
