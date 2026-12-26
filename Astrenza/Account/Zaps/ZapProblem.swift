import Foundation
import WalletCore
import ZapCore
import Zaps

/// Why a zap was not made, in the words the user reads. Nothing here ever holds an invoice or the wallet's address.
indirect enum ZapProblem: Error, Hashable {
  /// The server of the person's lightning address led to no invoice.
  case server(ZapServerFailure, address: String)
  /// The request to zap could not be signed or written.
  case writing(WriteProblem)
  /// The wallet did not pay.
  case wallet(WalletFailure.Reason)
  /// The payment could not be written down first, so the wallet was not asked.
  case notKept

  var title: String { String(localized: "Nothing was paid") }

  var message: String {
    switch self {
    case .server(let failure, let address): Self.message(failure, address)
    case .writing(let problem): problem.message
    case .wallet(let reason): reason.message
    case .notKept:
      String(localized: "The payment could not be written down on this device, so your wallet was not asked.")
    }
  }

  private static func message(_ failure: ZapServerFailure, _ address: String) -> String {
    switch failure {
    case .unreachable: String(localized: "The server of \(address) could not be reached. Try again.")
    case .service(let refusal), .invoice(.server(let refusal)): message(refusal, address)
    case .invoice(.unreadable): String(localized: "The server of \(address) sent an invoice that cannot be read.")
    case .invoice(.otherNetwork): String(localized: "The server of \(address) sent an invoice for a test network.")
    case .invoice(.wrongAmount):
      String(localized: "The server of \(address) sent an invoice for another amount than you chose.")
    case .invoice(.wrongDescription):
      String(localized: "The server of \(address) sent an invoice that was not made for this zap.")
    case .invoice(.expired):
      String(
        localized: """
          The server of \(address) sent an invoice that has ended already. Look whether this device's clock is right.
          """)
    }
  }

  private static func message(_ refusal: ZapServiceRefusal, _ address: String) -> String {
    switch refusal {
    case .unreadable: String(localized: "The server of \(address) gave an answer that cannot be read.")
    case .refused(let words?): String(localized: "The server of \(address) refused: \(words)")
    case .refused(nil): String(localized: "The server of \(address) does not know this address.")
    case .takesNoZaps: String(localized: "\(address) takes payments, but no zaps.")
    case .wantsPayerData:
      String(localized: "The server of \(address) wants to know who pays, and Astrenza does not tell it.")
    }
  }
}

/// What became of a payment that no open sheet says the end of.
struct ZapNews: Hashable {
  let satoshis: Int64
  let name: String
  let end: ZapEnd

  static let saidFailed = String(localized: "Your wallet says that this payment failed")
  static let lookFirst =
    String(
      localized: "Look in your wallet before you zap again. If this was paid after all, another zap pays once more.")

  var title: String {
    switch end {
    case .paid: String(localized: "Zap sent")
    case .notPaid(let problem): problem.title
    case .failed: Self.saidFailed
    case .unknown: String(localized: "It is not known whether this was paid")
    }
  }

  var message: String {
    let sats = ZapText.sats(satoshis)
    return switch end {
    case .paid: String(localized: "Your wallet paid \(sats) to \(name).")
    case .notPaid(let problem):
      Sentences.joined(String(localized: "Your wallet did not pay \(sats) to \(name)."), problem.message)
    case .failed: Sentences.joined(String(localized: "It was to pay \(sats) to \(name)."), Self.lookFirst)
    case .unknown:
      String(
        localized: """
          Your wallet was asked to pay \(sats) to \(name) and has not said how it ended. Astrenza asks it again, and \
          does not pay a second time. What is known stands in Settings, under Wallet and zaps on the account's page.
          """)
    }
  }
}

extension WalletFailure.Reason {
  /// Why, in the words the user reads.
  var message: String {
    switch self {
    case .unreachable:
      String(localized: "The relay of your wallet could not be reached. Check the connection and try again.")
    case .notThere:
      String(
        localized: """
          Your wallet was not found on its relay. Open it and try again. If it stays like this, connect it again.
          """)
    case .notOffered: String(localized: "Your wallet does not allow this connection to do that.")
    case .unknownCipher: String(localized: "Your wallet only reads messages in a form that Astrenza does not write.")
    case .notTaken: String(localized: "The relay of your wallet did not take the request.")
    case .silent: String(localized: "Your wallet did not answer.")
    case .unreadable: String(localized: "Your wallet gave an answer that cannot be read.")
    case .unproven: String(localized: "Your wallet says that it paid, but what it sent does not prove it.")
    case .refused(let code, let words): Self.message(code, words)
    case .ended: String(localized: "The connection to your wallet was closed.")
    }
  }

  private static func message(_ code: String, _ words: String?) -> String {
    switch code {
    case "INSUFFICIENT_BALANCE": String(localized: "There is not enough in your wallet.")
    case "QUOTA_EXCEEDED":
      String(localized: "What your wallet lets this app spend is used up. Your wallet can allow more.")
    case "UNAUTHORIZED": String(localized: "Your wallet does not know this connection any more. Connect it again.")
    case "PAYMENT_FAILED":
      words.map { String(localized: "The payment failed: \($0)") } ?? String(localized: "The payment failed.")
    default: words.map { String(localized: "Your wallet refused: \($0)") } ?? String(localized: "Your wallet refused.")
    }
  }
}

enum ZapText {
  static func sats(_ count: Int64) -> String { String(localized: "\(count) sats") }
}
