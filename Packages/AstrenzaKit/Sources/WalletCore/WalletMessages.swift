import Foundation
import ZapCore

/// What a wallet is asked (NIP-47).
public enum WalletCall: Hashable, Sendable {
  /// Its name and what this connection may do.
  case information
  /// Spends money. Only an invoice that was checked, and each one once.
  case pay(ZapInvoice)
  /// What became of a payment.
  case lookUp(ZapPayment)

  var method: String {
    switch self {
    case .information: "get_info"
    case .pay: "pay_invoice"
    case .lookUp: "lookup_invoice"
    }
  }

  /// Asked a second time it could spend a second time.
  var spends: Bool { if case .pay = self { true } else { false } }

  /// The request as it is encrypted.
  var text: String {
    let parameters: [String: String] =
      switch self {
      case .information: [:]
      case .pay(let invoice): ["invoice": invoice.bolt11.text]
      case .lookUp(let payment): ["payment_hash": payment.paymentHash, "invoice": payment.invoice]
      }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let data = try? encoder.encode(Request(method: method, params: parameters)),
      let text = String(bytes: data, encoding: .utf8)
    else { preconditionFailure("strings always encode") }
    return text
  }

  private struct Request: Encodable {
    let method: String
    let params: [String: String]
  }
}

public enum WalletAnswer: Hashable, Sendable {
  case information(WalletInformation)
  case paid
  case found(WalletFinding)
}

public struct WalletInformation: Hashable, Sendable {
  /// What the wallet calls itself, on one short line.
  public let name: String?
  /// Whether it says that its money is that of a test network.
  public let isTestNetwork: Bool
  /// Whether this connection may pay; true when the wallet does not say.
  public let mayPay: Bool

  public init(name: String?, isTestNetwork: Bool, mayPay: Bool) {
    (self.name, self.isTestNetwork, self.mayPay) = (name, isTestNetwork, mayPay)
  }
}

/// What a wallet knows of a payment.
public enum WalletFinding: Hashable, Sendable {
  case paid
  /// It ended without paying.
  case failed
  /// On its way, or the wallet does not say.
  case open
  /// The wallet knows no such payment. Some look only through what was paid to them, so this is no "not paid".
  case notFound
}

/// Why there is no answer.
public struct WalletFailure: Error, Hashable, Sendable {
  public enum Reason: Error, Hashable, Sendable {
    /// None of its relays answers.
    case unreachable
    /// Its relays answer, but the wallet never said there what it can do.
    case notThere
    /// The wallet does not do this for this connection.
    case notOffered
    /// It reads only messages in a form this app does not write.
    case unknownCipher
    /// The relay refused to pass the request on.
    case notTaken
    case silent
    /// An answer that says nothing.
    case unreadable
    /// It says that it paid, without the preimage that only a payment brings.
    case unproven
    /// The wallet's own error: its code (NIP-47) and words.
    case refused(String, String?)
    /// Nobody waits any more.
    case ended
  }

  public let reason: Reason
  /// Whether the wallet may have got the request: then a payment may have been made.
  public let mayHaveArrived: Bool

  public init(_ reason: Reason, mayHaveArrived: Bool) {
    (self.reason, self.mayHaveArrived) = (reason, mayHaveArrived)
  }
}

/// How a payment ended, as far as the wallet's answer to `pay` says.
public enum PaymentOutcome: Hashable, Sendable {
  case paid
  /// No money moved: the request never reached the wallet, or it refused before it began.
  case notPaid(WalletFailure.Reason)
  /// The wallet says it failed. It may mean only that it took too long, so it is asked once more what became of it.
  case failed(WalletFailure.Reason)
  /// Nobody knows. It is looked up, and never paid again.
  case unknown(WalletFailure.Reason)

  public init(_ result: Result<WalletAnswer, WalletFailure>) {
    switch result {
    case .success(.paid): self = .paid
    case .success: self = .unknown(.unreadable)
    case .failure(let failure) where !failure.mayHaveArrived: self = .notPaid(failure.reason)
    case .failure(let failure):
      guard case .refused(let code, _) = failure.reason else {
        self = .unknown(failure.reason)
        return
      }
      if code == "PAYMENT_FAILED" {
        self = .failed(failure.reason)
      } else {
        self = Self.before.contains(code) ? .notPaid(failure.reason) : .unknown(failure.reason)
      }
    }
  }

  /// The errors a wallet gives instead of paying. `INTERNAL`, `OTHER` and any it made up say nothing about when.
  private static let before: Set = [
    "RATE_LIMITED", "NOT_IMPLEMENTED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RESTRICTED", "UNAUTHORIZED",
    "UNSUPPORTED_ENCRYPTION",
  ]
}
