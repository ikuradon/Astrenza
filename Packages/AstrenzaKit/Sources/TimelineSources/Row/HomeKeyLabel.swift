import NostrKit

/// A short form of a key for a name line before the profile is stored: `npub1` and the first and last characters.
public enum HomeKeyLabel {
  public static func short(_ key: PublicKey) -> String {
    guard let npub = try? NIP19Entity.npub(key).bech32() else { return String(key.hex.prefix(12)) }
    return String(npub.prefix(12)) + "…" + String(npub.suffix(4))
  }
}
