import NostrKit

/// A short form of a key for a name line before the profile is stored, and of an id in a text: `npub1` or `note1` and
/// the first and last characters.
public enum HomeKeyLabel {
  public static func short(_ key: PublicKey) -> String {
    guard let npub = try? NIP19Entity.npub(key).bech32() else { return String(key.hex.prefix(12)) }
    return shortened(npub)
  }

  /// The same for letters so large that the other one has no room.
  public static func shortest(_ key: PublicKey) -> String {
    let short = short(key)
    return short.contains("…") ? String(short.prefix(8)) + "…" + String(short.suffix(4)) : short
  }

  /// Its last four alone, for the largest letters with something else on the line.
  public static func end(_ key: PublicKey) -> String {
    let short = short(key)
    return short.contains("…") ? String(short.prefix(4)) + "…" + String(short.suffix(4)) : short
  }

  public static func short(_ id: EventID) -> String {
    guard let note = try? NIP19Entity.note(id).bech32() else { return String(id.hex.prefix(12)) }
    return shortened(note)
  }

  public static func short(_ post: PostName) -> String {
    switch post {
    case .id(let id): return short(id)
    case .address(let address):
      guard let code = try? NIP19Entity.naddr(AddressPointer(coordinate: address)).bech32() else {
        return short(address.pubkey)
      }
      return shortened(code)
    }
  }

  private static func shortened(_ code: String) -> String { String(code.prefix(12)) + "…" + String(code.suffix(4)) }
}
