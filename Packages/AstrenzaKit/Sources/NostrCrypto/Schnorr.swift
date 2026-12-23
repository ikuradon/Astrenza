import P256K

/// BIP-340 Schnorr verification over secp256k1 (libsecp256k1 through swift-secp256k1).
///
/// Verification only: signing needs a `SecretKey`, which signs whole events and nothing else.
public enum Schnorr {
  /// True when `signature` (64 bytes) is a valid BIP-340 signature of `message` (any length, 32 bytes for Nostr ids)
  /// by the x-only public key `publicKey` (32 bytes). Wrong lengths, a key that is not on the curve and a signature
  /// with out-of-range values are all simply invalid.
  public static func isValid(signature: [UInt8], message: [UInt8], publicKey: [UInt8]) -> Bool {
    guard signature.count == 64, publicKey.count == 32,
      let key = try? P256K.Schnorr.XonlyKey(dataRepresentation: publicKey),
      let schnorrSignature = try? P256K.Schnorr.SchnorrSignature(dataRepresentation: signature)
    else { return false }
    return key.isValid(schnorrSignature, for: message)
  }
}
