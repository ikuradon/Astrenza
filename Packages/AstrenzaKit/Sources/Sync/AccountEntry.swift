import Foundation
import NostrCrypto
import NostrKit

/// What the entry field accepts: an `npub`, an `nprofile` or an `nsec` (with or without `nostr:`), or a NIP-05 address.
public enum AccountEntry {
  public enum Failure: Error, Hashable, Sendable {
    case unrecognised
    case lookup(NIP05LookupError)
  }

  /// The account's key, and the relays its NIP-05 document lists (nil for a bech32 entry).
  public static func resolve(_ text: String, nip05: any NIP05Resolving) async throws(Failure) -> (
    PublicKey, relays: [String]?
  ) {
    let entry = bare(text)
    if let entity = try? NIP19Entity(bech32: entry) {
      switch entity {
      case .npub(let key): return (key, nil)
      case .nprofile(let pointer): return (pointer.pubkey, nil)
      default: throw .unrecognised
      }
    }
    guard let address = NIP05Address(entry) else { throw .unrecognised }
    do {
      let resolution = try await nip05.resolve(address)
      return (resolution.publicKey, resolution.relays)
    } catch {
      throw .lookup(error)
    }
  }

  /// The private key the entry is; nil for anything else, a damaged one included.
  public static func privateKey(_ text: String) -> SecretKey? { SecretKey(nsec: bare(text)) }

  /// The entry begins as a private key does, whole or not: it is never shown, looked up or repeated.
  public static func beginsPrivateKey(_ text: String) -> Bool { bare(text).lowercased().hasPrefix("nsec1") }

  /// The entry without the space around it and `nostr:`.
  private static func bare(_ text: String) -> String {
    let entry = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return entry.lowercased().hasPrefix("nostr:") ? String(entry.dropFirst(6)) : entry
  }
}
