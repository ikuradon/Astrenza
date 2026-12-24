import Crypto
import Foundation
import NostrCrypto
import NostrKit
import RelayCore

/// Names one request; the signer's answer carries it. 128 random bits, so nobody but the signer can answer it.
public struct SignerRequestID: Hashable, Comparable, Sendable {
  let text: String

  package init(_ text: String) {
    self.text = text
  }

  package static func random() -> SignerRequestID {
    SignerRequestID(SymmetricKey(size: .bits128).withUnsafeBytes { Hex.encode($0) })
  }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.text < rhs.text }
}

/// Something asked of a remote signer.
public enum SignerCall: Sendable {
  /// Introduces this app, with the secret of the signer's address.
  case connect(ConnectionSecret?)
  /// Which account the signer signs for.
  case account
  case sign(EventDraft)
  /// The text, for the account and `other` alone (NIP-44).
  case encrypt(String, to: PublicKey)
  /// The text of `payload`, which the account and `other` share.
  case decrypt(String, from: PublicKey)
  /// The relays the signer wants to be asked on.
  case relays

  /// Whether a second request does no harm. A secret counts once, so a second `connect` is refused by the signer that
  /// took the first.
  var mayBeAskedAgain: Bool {
    if case .connect = self { false } else { true }
  }

  /// Answered by the signer itself, without its user.
  var needsNobody: Bool {
    switch self {
    case .account, .relays: true
    case .connect, .sign, .encrypt, .decrypt: false
    }
  }

  func message(id: String, signer: PublicKey) -> String {
    let (method, params): (String, [String]) =
      switch self {
      case .connect(let secret):
        ("connect", [signer.hex, secret?.text ?? "", SignerPermissions.text, json(["name": ClientName.text])])
      case .account: ("get_public_key", [])
      case .sign(let draft): ("sign_event", [json(Unsigned(draft))])
      case .encrypt(let text, let other): ("nip44_encrypt", [other.hex, text])
      case .decrypt(let payload, let other):
        // NIP-04, as older clients wrote it, names its initialisation vector.
        (payload.contains("?iv=") ? "nip04_decrypt" : "nip44_decrypt", [other.hex, payload])
      case .relays: ("switch_relays", [])
      }
    return json(Request(id: id, method: method, params: params))
  }

  /// What `result` says in answer to this; nil when it is no answer to it.
  func answer(_ result: String?) -> SignerAnswer? {
    switch self {
    case .connect: result.map { _ in .connected }
    case .account: result.flatMap(PublicKey.init(hex:)).map(SignerAnswer.account)
    case .sign: result.flatMap { try? Event(json: $0) }.map(SignerAnswer.signed)
    case .encrypt, .decrypt: result.map(SignerAnswer.text)
    // `null`, or anything else that is no list: nothing changes.
    case .relays: .relays(SignerRelays.usable(result.flatMap(Self.strings) ?? []))
    }
  }

  private static func strings(_ json: String) -> [String]? {
    try? JSONDecoder().decode([String].self, from: Data(json.utf8))
  }

  private struct Request: Encodable {
    let id: String
    let method: String
    let params: [String]
  }

  private struct Unsigned: Encodable {
    let kind: Int
    let content: String
    let tags: [[String]]
    let createdAt: Int64

    init(_ draft: EventDraft) {
      (kind, content, tags, createdAt) = (draft.kind, draft.content, draft.tags.map(\.fields), draft.createdAt)
    }
  }

  private func json(_ value: some Encodable) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // `created_at`.
    encoder.keyEncodingStrategy = .convertToSnakeCase
    guard let data = try? encoder.encode(value), let text = String(validating: data, as: UTF8.self) else {
      preconditionFailure("strings and integers always encode")
    }
    return text
  }
}

/// What a remote signer answered.
public enum SignerAnswer: Hashable, Sendable {
  case connected
  case account(PublicKey)
  /// As it came: whoever asked checks that it is the event asked for, signed by the account.
  case signed(Event)
  case text(String)
  /// Empty when nothing changes.
  case relays([RelayURL])
}

/// Why a remote signer gave no answer that counts. It carries nothing of a key, a secret or what was asked.
public enum SignerFailure: Error, Hashable, Sendable {
  /// None of its relays could be reached.
  case unreachable
  /// The signer is an app on this device, and nothing answers at its address: it does not run, or the device does not
  /// trust its certificate, which looks the same from here.
  case notRunning
  /// Its relays, or the format, refused the request.
  case notTaken
  /// A signer on this device refused the address it was connected with: it was used already, or is too old.
  case addressNotTaken
  /// A signer on this device refused a request before it read it: most likely its user removed this app there.
  case notListed
  /// The request went out and nothing came back in time.
  case silent
  /// The same, or no relay took it, for a request longer than every signer and relay takes: the length may be why.
  case tooLong
  /// The signer said no, in its own words when it gave any.
  case refused(String?)
  /// It signs for another account than the one this connection was made for.
  case otherAccount
  /// It answered with something else than was asked for.
  case wrongAnswer
  /// It wants a page opened that this app does not open: not `https`, or no public host.
  case unusablePage
  /// The user did not want the signer's page opened.
  case declined
  /// The connection was closed, or nobody waits any more.
  case ended
}

extension SignerFailure {
  /// Nobody could be asked, so nothing was refused.
  public var wasNotReached: Bool { self == .unreachable || self == .notRunning }

  /// The signer said that it cannot read a text, so asking again would change nothing. NIP-46 has words for that, no
  /// codes: what is not clearly this is a refusal, since a text given up by mistake is lost.
  public var saysUnreadable: Bool {
    guard case .refused(let said?) = self else { return false }
    let answer = said.lowercased()
    guard !Self.denials.contains(where: answer.contains) else { return false }
    let words = Set(answer.split { !$0.isLetter }.map(String.init))
    return !words.isDisjoint(with: Self.damages)
      || (answer.contains("decrypt") && !words.isDisjoint(with: Self.failures))
  }

  /// Any of them says that somebody, or the signer's settings, did not allow it, or that it does not know the question.
  private static let denials = [
    "permission", "allow", "denied", "deny", "reject", "refus", "authori", "declin", "forbid", "approv", "cancel",
    "timeout", "timed out", "support", "unknown", "implement", "method", "locked",
  ]
  private static let damages: Set<String> = [
    "mac", "hmac", "padding", "base", "payload", "ciphertext", "malformed", "corrupt", "corrupted",
  ]
  private static let failures: Set<String> = [
    "failed", "failure", "fail", "could", "cannot", "can", "unable", "error", "not",
  ]
}

/// A page the signer wants its user to open before it goes on (NIP-46, `auth_url`).
public struct SignerPage: Hashable, Sendable {
  /// `https`, with a public host.
  public let url: URL
  /// What the user is shown before it is opened: ASCII, so no letter can pass for another.
  public let host: String
}

/// An answer as it arrives.
struct SignerReply: Decodable {
  let id: String
  let result: String?
  let error: String?

  init?(_ text: String) {
    guard let reply = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
    self = reply
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    // Something else than a text in these is an answer all the same, only one that says nothing.
    result = try? container.decode(String.self, forKey: .result)
    error = (try? container.decode(String.self, forKey: .error)).flatMap { $0.isEmpty ? nil : $0 }
  }

  private enum CodingKeys: String, CodingKey {
    case id, result, error
  }
}
