/// What the app asks a remote signer to allow, in one place: exactly what it signs, encrypts and reads.
///
/// A signer may ask its user again for anything that is missing here, so whoever teaches the app a new kind adds it.
public enum SignerPermissions {
  /// The kinds the app signs: profile, posts, follow list, deletions, reposts, reactions, the seals of direct messages,
  /// zap requests, pinned posts, relay list, bookmarks, custom emoji, the relays for messages, relay AUTH, the permission to upload a
  /// picture, what a push server is asked with (NIP-98), and lists of people of both kinds.
  public static let kinds = [
    0, 1, 3, 5, 6, 7, 13, 16, 9_734, 10_001, 10_002, 10_003, 10_030, 10_050, 22_242, 24_242, 27_235, 30_000, 39_089,
  ]
  /// They write and read direct messages, and read the private part of a mute list. `nip04_decrypt` is for what older
  /// clients wrote.
  static let methods = ["nip44_encrypt", "nip44_decrypt", "nip04_decrypt"]

  /// As NIP-46 writes them: `sign_event:1,nip44_decrypt`.
  static let text = (kinds.map { "sign_event:\($0)" } + methods).joined(separator: ",")
}
