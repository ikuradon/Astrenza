import NostrCrypto
import NostrKit

#if DEBUG
  extension Bolt11 {
    /// An invoice nobody can pay, for tests and the fixture account: it is signed by no node (its signature is all
    /// zeros), and its payment hash is made up.
    public struct MadeUp: Sendable {
      /// `lnbc` and the amount.
      public var prefix: String
      public var createdAt: Int64
      public var expiry: Int64?
      public var paymentHash: String
      public var descriptionHash: String?
      /// Further fields, by the letter they stand under.
      public var fields: [(letter: Character, values: [UInt8])] = []

      public init(millisatoshis: Int64, createdAt: Int64, description: String, preimage: String) {
        prefix = "lnbc\(millisatoshis * 10)p"
        self.createdAt = createdAt
        paymentHash = Digest.sha256(Hex.decode(preimage) ?? [])
        descriptionHash = Digest.sha256(description.utf8)
      }

      public var text: String {
        var values = Self.values(of: createdAt, count: 7)
        values += field("p", Self.values(of: paymentHash))
        if let descriptionHash { values += field("h", Self.values(of: descriptionHash)) }
        if let expiry { values += field("x", Self.values(of: expiry, count: 7)) }
        for (letter, content) in fields { values += field(letter, content) }
        return Bech32.encode(hrp: prefix, values: values + [UInt8](repeating: 0, count: 104))
      }

      private func field(_ letter: Character, _ content: [UInt8]) -> [UInt8] {
        let letters = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
        return [UInt8(letters.firstIndex(of: letter) ?? 0)] + Self.values(of: Int64(content.count), count: 2) + content
      }

      public static func values(of hash: String) -> [UInt8] {
        Bech32.convertBits(Hex.decode(hash) ?? [], from: 8, to: 5, pad: true) ?? []
      }

      private static func values(of number: Int64, count: Int) -> [UInt8] {
        (0..<count).map { UInt8(number >> (5 * Int64(count - 1 - $0)) & 31) }
      }
    }
  }

  extension ZapReceipt {
    /// A receipt as an address server writes it, over an invoice nobody can pay. `sender` and `provider` sign.
    public static func madeUp(
      satoshis: Int64, comment: String = "", for post: Event? = nil, to receiver: ZapReceiver, at time: Int64,
      sender: (EventDraft) throws -> Event, provider: (EventDraft) throws -> Event
    ) rethrows -> Event {
      let targets: [Tag] = [["p", receiver.person.hex]] + (post.map { [["e", $0.id.hex]] } ?? [])
      let request = try sender(
        EventDraft(
          kind: requestKind, content: comment,
          tags: [
            ["relays", "wss://relay.example.com"], ["amount", String(satoshis * 1_000)],
            ["lnurl", receiver.address.lnurl],
          ] + targets, createdAt: time - 5))
      let invoice = Bolt11.MadeUp(
        millisatoshis: satoshis * 1_000, createdAt: time - 4, description: request.rawJSONString,
        preimage: request.id.hex)
      return try provider(
        EventDraft(
          kind: kind, content: "",
          tags: targets + [["bolt11", invoice.text], ["description", request.rawJSONString]],
          createdAt: time))
    }
  }
#endif
