/// What the app asks a remote signer to allow, in one place: exactly what it signs and reads.
///
/// A signer may ask its user again for anything that is missing here, so whoever teaches the app a new kind adds it.
public enum SignerPermissions {
  /// The kinds the app signs: profile, posts, follow list, deletions, reposts, reactions, zap requests, relay list, relay
  /// AUTH, and the permission to upload a picture.
  public static let kinds = [0, 1, 3, 5, 6, 7, 16, 9_734, 10_002, 22_242, 24_242]
  /// They read the private part of a mute list.
  static let methods = ["nip44_decrypt", "nip04_decrypt"]

  /// As NIP-46 writes them: `sign_event:1,nip44_decrypt`.
  static let text = (kinds.map { "sign_event:\($0)" } + methods).joined(separator: ",")
}
