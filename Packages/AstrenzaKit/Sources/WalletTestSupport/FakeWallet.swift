import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import WalletCore

#if DEBUG
  /// A wallet (NIP-47) for tests, with a throwaway key. It pays nothing: it writes down what it was asked to pay. Pure:
  /// an event in, its answers out.
  public struct FakeWallet: Sendable {
    public struct Asked: Hashable, Sendable {
      public let method: String
      public let params: [String: String]
      public let client: PublicKey
      public let event: Event
    }

    private struct Request: Decodable {
      let method: String
      let params: [String: String]
    }

    public let own: TestSigner
    /// The key it gave the app.
    public let client: TestSigner
    public var methods = "pay_invoice lookup_invoice get_info"
    /// The forms it says it reads; nil: it says nothing, like the first wallets.
    public var encryption: String? = "nip44_v2 nip04"
    public var name = "Example Wallet"
    /// What it shows for every payment: the preimage of the tests' invoices.
    public var preimage = String(repeating: "1", count: 64)
    /// It hears everything, pays, and says nothing.
    public var isSilent = false
    /// The whole answer to a method, in place of its own.
    public var answers: [String: String] = [:]
    public private(set) var asked: [Asked] = []

    public init(own: TestSigner, client: TestSigner) {
      (self.own, self.client) = (own, client)
    }

    /// The invoices it was asked to pay, in order, each as often as it was asked.
    public var paid: [String] { asked.filter { $0.method == "pay_invoice" }.compactMap { $0.params["invoice"] } }

    /// The address it shows its user.
    public func address(on relays: [String]) -> String {
      "nostr+walletconnect://\(own.publicKey.hex)?"
        + relays.map { "relay=\($0)" }.joined(separator: "&") + "&secret=\(Hex.encode(client.accountKey.bytes))"
    }

    /// Its word on what it can do.
    public func announcement(at time: Int64 = 1_700_000_000) -> Event {
      own.sign(
        createdAt: time, kind: 13_194, tags: encryption.map { [["encryption", $0]] } ?? [], content: methods)
    }

    /// Its answers to `event`; none to one it cannot read.
    public mutating func answers(to event: Event) -> [Event] {
      guard event.kind == WalletMachine.requestKind, event.pubkey == client.publicKey,
        event.tags(named: "p").contains(where: { $0.value == own.publicKey.hex }),
        let text = try? own.accountKey.decrypt(event.content, from: event.pubkey),
        let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8))
      else { return [] }
      asked.append(Asked(method: request.method, params: request.params, client: event.pubkey, event: event))
      return isSilent ? [] : [reply(answers[request.method] ?? usual(request), to: event)]
    }

    /// An answer to `event`, in the form it was asked in.
    public func reply(_ text: String, to event: Event) -> Event {
      let cipher = event.tags(named: "encryption").first?.value.flatMap(WalletCipher.init) ?? .nip04
      let content = (try? cipher.encrypt(text, with: own.accountKey, to: event.pubkey)) ?? ""
      return own.sign(
        createdAt: event.createdAt, kind: 23_195, tags: [["p", event.pubkey.hex], ["e", event.id.hex]],
        content: content)
    }

    private func usual(_ request: Request) -> String {
      switch request.method {
      case "get_info":
        #"{"result_type":"get_info","error":null,"result":{"alias":"\#(name)","network":"mainnet"}}"#
      case "pay_invoice":
        #"{"result_type":"pay_invoice","result":{"preimage":"\#(preimage)"}}"#
      case "lookup_invoice":
        paid.contains(request.params["invoice"] ?? "")
          ? #"{"result_type":"lookup_invoice","result":{"type":"outgoing","state":"settled"}}"#
          : #"{"result_type":"lookup_invoice","error":{"code":"NOT_FOUND","message":"not found"}}"#
      default: #"{"result_type":"\#(request.method)","error":{"code":"NOT_IMPLEMENTED","message":""}}"#
      }
    }
  }
#endif
