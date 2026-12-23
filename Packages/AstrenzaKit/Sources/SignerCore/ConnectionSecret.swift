import Crypto
import NostrKit

/// The secret of a connection address. Whoever has it can connect in the user's place, so it says nothing of itself
/// when it is printed, dumped or mirrored, and it is kept nowhere: it is only needed until the signer answered once.
public struct ConnectionSecret: Sendable {
  let text: String

  /// Nil for an empty one, which is none.
  init?(_ text: String) {
    guard !text.isEmpty else { return nil }
    self.text = text
  }

  /// A new one: 128 random bits.
  static func random() -> ConnectionSecret {
    // A new key is what swift-crypto makes of secure random bytes.
    ConnectionSecret(unchecked: SymmetricKey(size: .bits128).withUnsafeBytes { Hex.encode($0) })
  }

  private init(unchecked text: String) {
    self.text = text
  }

  /// By bytes: Swift compares strings by what they look like.
  func isSame(as other: String) -> Bool { text.utf8.elementsEqual(other.utf8) }
}

extension ConnectionSecret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "ConnectionSecret(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
