import NostrKit

/// A short form of a key for a name line before the profile is stored, and of an id in a text: `npub1` or `note1` and
/// the first and last characters.
public enum HomeKeyLabel {
  public static func short(_ key: PublicKey) -> String {
    guard let npub = try? NIP19Entity.npub(key).bech32() else { return String(key.hex.prefix(12)) }
    return shortened(npub)
  }

  public static func short(_ id: EventID) -> String {
    guard let note = try? NIP19Entity.note(id).bech32() else { return String(id.hex.prefix(12)) }
    return shortened(note)
  }

  private static func shortened(_ code: String) -> String { String(code.prefix(12)) + "…" + String(code.suffix(4)) }
}
