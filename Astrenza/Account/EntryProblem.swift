import SignerCore
import Sync
import SyncCore

/// Why a lookup failed, worded without the entry or the address (they are never echoed or logged).
enum EntryProblem: Hashable, Sendable {
  case unrecognised
  /// An entry that begins as a private key does and is no valid one.
  case damagedKey
  case lookup(NIP05LookupError)
  case storeUnavailable
  case bunker(BunkerAddress.Refusal)
  case signer(SignerFailure)

  init(_ failure: AccountEntry.Failure) {
    switch failure {
    case .unrecognised: self = .unrecognised
    case .lookup(let error): self = .lookup(error)
    }
  }

  var message: String {
    switch self {
    case .unrecognised:
      "Enter an npub, an nsec, a NIP-05 address such as name@example.com, or the bunker address of a signer."
    case .damagedKey:
      "This private key is not complete, has a mistake in it or has other text around it. Copy only the key."
    case .lookup(let error): Self.message(error)
    case .storeUnavailable: "The account's storage on this device could not be opened."
    case .bunker(let refusal): SignerPairingModel.message(refusal)
    case .signer(let failure): failure.message
    }
  }

  private static func message(_ error: NIP05LookupError) -> String {
    switch error {
    case .notAPublicHost: "This NIP-05 address does not name a public server."
    case .redirectRefused: "The NIP-05 server answered with a redirect, which is not followed."
    case .notHTTPS: "The NIP-05 server must answer over HTTPS."
    case .network: "The NIP-05 server could not be reached. Check the connection and try again."
    case .timedOut: "The NIP-05 server did not answer in time. Try again later."
    case .status(let code): "The NIP-05 server answered with HTTP status \(code)."
    case .tooLarge: "The NIP-05 server sent a document that is too large."
    case .invalidDocument: "The NIP-05 server sent a document that could not be read."
    case .nameNotFound: "The NIP-05 server does not know this name."
    case .otherKey: "The NIP-05 server names a different key for this address."
    }
  }
}
