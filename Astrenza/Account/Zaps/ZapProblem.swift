import Foundation
import WalletCore
import ZapCore
import Zaps

/// Why a zap was not made, or is not known to be made, in the words the user reads. Nothing here ever holds an invoice
/// or the wallet's address.
indirect enum ZapProblem: Error, Hashable {
  /// The server of the person's lightning address led to no invoice.
  case server(ZapServerFailure, address: String)
  /// The request to zap could not be signed or written.
  case writing(WriteProblem)
  /// The wallet did not pay.
  case wallet(WalletFailure.Reason)
  /// The payment could not be written down first, so the wallet was not asked.
  case notKept
  /// The wallet was asked, and nobody knows whether it paid. With the amount and the person.
  case notKnown(Int64, name: String)

  var title: String {
    if case .notKnown = self { "It is not known whether this was paid" } else { "Nothing was paid" }
  }

  var message: String {
    switch self {
    case .server(let failure, let address): Self.message(failure, address)
    case .writing(let problem): problem.message
    case .wallet(let reason): reason.message
    case .notKept: "The payment could not be written down on this device, so your wallet was not asked."
    case .notKnown(let satoshis, let name):
      "Your wallet was asked to pay \(ZapText.sats(satoshis)) to \(name) and has not said how it ended. Astrenza asks "
        + "it again, and does not pay a second time. Settings, under Wallet and zaps, say what is known."
    }
  }

  private static func message(_ failure: ZapServerFailure, _ address: String) -> String {
    switch failure {
    case .unreachable: "The server of \(address) could not be reached. Try again."
    case .service(let refusal), .invoice(.server(let refusal)): message(refusal, address)
    case .invoice(.unreadable): "The server of \(address) sent an invoice that cannot be read."
    case .invoice(.otherNetwork): "The server of \(address) sent an invoice for a test network."
    case .invoice(.wrongAmount): "The server of \(address) sent an invoice for another amount than you chose."
    case .invoice(.wrongDescription): "The server of \(address) sent an invoice that was not made for this zap."
    case .invoice(.expired):
      "The server of \(address) sent an invoice that has ended already. Look whether this device's clock is right."
    }
  }

  private static func message(_ refusal: ZapServiceRefusal, _ address: String) -> String {
    switch refusal {
    case .unreadable: "The server of \(address) gave an answer that cannot be read."
    case .refused(let words?): "The server of \(address) refused: \(words)"
    case .refused(nil): "The server of \(address) does not know this address."
    case .takesNoZaps: "\(address) takes payments, but no zaps."
    case .wantsPayerData: "The server of \(address) wants to know who pays, and Astrenza does not tell it."
    }
  }
}

extension WalletFailure.Reason {
  /// Why, in the words the user reads.
  var message: String {
    switch self {
    case .unreachable: "The relay of your wallet could not be reached. Check the connection and try again."
    case .notThere:
      "Your wallet was not found on its relay. Open it and try again. If it stays like this, connect it again."
    case .notOffered: "Your wallet does not allow this connection to do that."
    case .unknownCipher: "Your wallet only reads messages in a form that Astrenza does not write."
    case .notTaken: "The relay of your wallet did not take the request."
    case .silent: "Your wallet did not answer."
    case .unreadable: "Your wallet gave an answer that cannot be read."
    case .refused(let code, let words): Self.message(code, words)
    case .ended: "The connection to your wallet was closed."
    }
  }

  private static func message(_ code: String, _ words: String?) -> String {
    switch code {
    case "INSUFFICIENT_BALANCE": "There is not enough in your wallet."
    case "QUOTA_EXCEEDED": "What your wallet lets this app spend is used up. Your wallet can allow more."
    case "UNAUTHORIZED": "Your wallet does not know this connection any more. Connect it again."
    case "PAYMENT_FAILED": words.map { "The payment failed: \($0)" } ?? "The payment failed."
    default: words.map { "Your wallet refused: \($0)" } ?? "Your wallet refused."
    }
  }
}

enum ZapText {
  static func sats(_ count: Int64) -> String { count == 1 ? "1 sat" : "\(count.formatted()) sats" }
}
