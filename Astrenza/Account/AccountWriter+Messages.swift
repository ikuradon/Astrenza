import NostrCrypto
import NostrKit
import RemoteSigner
import SignerCore

/// What direct messages need of the account's key (docs/spec.md, "Direct messages").
extension AccountWriter {
  /// Writes and reads the account's messages, wherever its key is; nil without one, and while the Keychain cannot be
  /// asked.
  var cipher: (any AccountSigner)? {
    // Not through `signed`: a locked key is no refusal here, the message waits for it.
    if let key = try? backend.keys.signer(for: account) { return key }
    return remote.signer.map { RemoteCipher(signer: $0, writer: self) }
  }
}

/// The account's remote signer as its messages use it. Whoever sends one sees that it waits for the signer, as with a
/// post; what is read in the background says so in the Messages tab alone.
private struct RemoteCipher: AccountSigner {
  let signer: RemoteSigner
  let writer: AccountWriter

  var publicKey: PublicKey { signer.publicKey }
  var mayTakeLong: Bool { true }

  func sign(_ draft: EventDraft) async throws -> Event {
    do { return try await writer.signed(draft) } catch WriteProblem.signer(let failure) { throw failure }
  }

  func decryptOwn(_ payload: String) async throws -> String { try await signer.decryptOwn(payload) }

  func encrypt(_ text: String, to person: PublicKey) async throws -> String {
    try await writer.remote.whileWaiting { try await signer.encrypt(text, to: person) }
  }

  func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
    try await signer.decrypt(payload, from: person)
  }
}
