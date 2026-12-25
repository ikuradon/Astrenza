import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import SignerCore

#if DEBUG
  /// A remote signer (NIP-46) for tests, with two throwaway keys: its own, and the account's it signs for. Pure: an
  /// event in, its answers out.
  public struct FakeSigner: Sendable {
    public struct Asked: Hashable, Sendable {
      public let method: String
      public let params: [String]
      public let client: PublicKey
      public let event: EventID
    }

    private struct Request: Decodable {
      let id: String
      let method: String
      let params: [String]
    }

    public let own: TestSigner
    public var account: TestSigner
    /// What `connect` must bring.
    public var secret: String?
    /// It hears everything and says nothing, like one that waits for its user.
    public var isSilent = false
    /// The method it says nothing to.
    public var ignored: String?
    /// What it says instead of doing it, by method.
    public var refusals: [String: String] = [:]
    /// It wants this page opened before it signs, and answers once `opensPage` was called.
    public var page: String?
    /// What it answers to `switch_relays`.
    public var relays: [String]?
    /// Changes what it signs.
    public var tampering: (@Sendable (EventDraft) -> EventDraft)?
    public private(set) var asked: [Asked] = []
    private var held: [Event] = []

    public init(own: TestSigner, account: TestSigner, secret: String? = nil) {
      (self.own, self.account, self.secret) = (own, account, secret)
    }

    /// Its answers to `event`; none to one it cannot read.
    public mutating func answers(to event: Event) -> [Event] {
      guard event.kind == SignerMachine.kind, event.tags(named: "p").contains(where: { $0.value == own.publicKey.hex }),
        let text = try? own.accountKey.decryptNIP44(event.content, from: event.pubkey),
        let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8))
      else { return [] }
      asked.append(Asked(method: request.method, params: request.params, client: event.pubkey, event: event.id))
      guard !isSilent, request.method != ignored else { return [] }
      if let page, request.method == "sign_event" {
        held.append(event)
        return [reply(request.id, "auth_url", error: page, to: event.pubkey)]
      }
      let (result, error) = result(of: request)
      return [reply(request.id, result, error: error, to: event.pubkey)]
    }

    /// The user opened the page and agreed: the answers to what waited for it.
    public mutating func opensPage() -> [Event] {
      page = nil
      let events = held
      held = []
      return events.flatMap { answers(to: $0) }
    }

    /// The answer to an invitation: `secret` is what it returns.
    public func accepts(_ client: PublicKey, secret: String) -> Event {
      reply("scan", secret, error: nil, to: client)
    }

    private func result(of request: Request) -> (String?, String?) {
      if let refusal = refusals[request.method] { return (nil, refusal) }
      switch request.method {
      case "connect":
        return secret == nil || request.params.dropFirst().first == secret ? ("ack", nil) : (nil, "bad secret")
      case "get_public_key": return (account.publicKey.hex, nil)
      case "sign_event":
        guard let draft = request.params.first.flatMap(Self.draft) else { return (nil, "no event") }
        return ((try? account.accountKey.sign(tampering?(draft) ?? draft))?.rawJSONString, nil)
      case "nip44_encrypt": return cipher(request, account.accountKey.encryptNIP44, or: "cannot encrypt")
      case "nip44_decrypt", "nip04_decrypt": return cipher(request, account.accountKey.decrypt, or: "cannot decrypt")
      case "switch_relays":
        return (relays.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(bytes: $0, encoding: .utf8) }, nil)
      default: return (nil, "unknown method")
      }
    }

    private func cipher(
      _ request: Request, _ work: (String, PublicKey) throws -> String, or error: String
    ) -> (String?, String?) {
      guard request.params.count == 2, let other = PublicKey(hex: request.params[0]),
        let text = try? work(request.params[1], other)
      else { return (nil, error) }
      return (text, nil)
    }

    private static func draft(_ json: String) -> EventDraft? {
      struct Unsigned: Decodable {
        let kind: Int
        let content: String
        let tags: [[String]]
        let createdAt: Int64
      }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      guard let event = try? decoder.decode(Unsigned.self, from: Data(json.utf8)) else { return nil }
      return EventDraft(
        kind: event.kind, content: event.content, tags: event.tags.map { Tag($0) }, createdAt: event.createdAt)
    }

    private func reply(_ id: String, _ result: String?, error: String?, to client: PublicKey) -> Event {
      var fields = ["id": id]
      fields["result"] = result
      fields["error"] = error
      let text = (try? JSONEncoder().encode(fields)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
      let content = (try? own.accountKey.encryptNIP44(text, to: client)) ?? ""
      return own.sign(createdAt: 1_700_000_000, kind: SignerMachine.kind, tags: [["p", client.hex]], content: content)
    }
  }
#endif
