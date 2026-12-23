import ContentParser
import NostrCrypto
import NostrKit
import RelayCore

/// Who and what a zap is for.
public struct ZapTarget: Hashable, Sendable {
  public let recipient: PublicKey
  /// The post it is for; nil for one to the person.
  public let post: Event?

  public init(_ person: PublicKey) { (recipient, post) = (person, nil) }
  public init(post: Event) { (recipient, self.post) = (post.pubkey, post) }
}

/// What a tap on Zap asks for: just what the button and the sheet showed.
public struct ZapOrder: Hashable, Sendable {
  public let target: ZapTarget
  public let satoshis: Int64
  public let comment: String

  public init(_ target: ZapTarget, satoshis: Int64, comment: String = "") {
    (self.target, self.satoshis, self.comment) = (target, satoshis, comment)
  }

  /// In millisatoshis, as invoices count.
  public var amount: Int64 { satoshis * 1_000 }
}

extension EventDraft {
  /// A comment longer than this is not taken: it travels in an address, and some servers cut long ones.
  public static let zapCommentLimit = 280

  /// The wish to zap (NIP-57, kind 9734). It goes to the receiver's address server and to no relay; the server puts it
  /// into the receipt, on `relays`, where everybody can read who paid what and the comment. `lnurl` is the page of the
  /// receiver's address.
  public static func zapRequest(
    _ order: ZapOrder, lnurl: String, relays: [RelayURL], createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    let (target, comment) = (order.target, order.comment)
    guard !DraftTags.containsPrivateKeyPiece(comment) else { throw .containsPrivateKey }
    guard comment.unicodeScalars.count <= zapCommentLimit else { throw .tooLong }
    var tags: [Tag] = [
      Tag(["relays"] + relays.map(\.string)), ["amount", String(order.amount)], ["lnurl", lnurl],
      ["p", target.recipient.hex],
    ]
    if let post = target.post {
      tags += [["e", post.id.hex], kindTag(post)] + addressTags(post, seenOn: nil)
    }
    return EventDraft(kind: 9_734, content: comment, tags: tags, createdAt: createdAt)
  }
}
