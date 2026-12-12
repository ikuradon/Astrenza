import NostrKit

extension NIP05Address {
  /// An address a test writes out, which must parse: a typo stops the test run at once instead of a force unwrap.
  public static func valid(_ text: String) -> NIP05Address {
    guard let address = NIP05Address(text) else { preconditionFailure("not a NIP-05 address: \(text)") }
    return address
  }
}
