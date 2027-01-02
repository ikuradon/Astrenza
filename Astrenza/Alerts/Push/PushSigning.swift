import NostrCrypto
import NostrKit
import TimelineSources

extension AppModel {
  /// Whether the account can sign for a push server now.
  enum PushSigning {
    case signs
    /// It only reads.
    case never
    /// Its signer is asked only while it is the account shown, whose screens say that it is waited for.
    case whenShown
  }

  func pushSigning(of account: PublicKey) -> PushSigning {
    guard let entry = accounts.first(where: { $0.account == account }), entry.canWrite else { return .never }
    return entry.signsRemotely && tabs?.session.account != account ? .whenShown : .signs
  }

  /// `draft` for a push server, by a tap. The account shown signs as it does everything else. Another one of this
  /// device does with its key, which answers at once: nothing of it is opened for that, and no relay is asked.
  func sign(_ draft: EventDraft, for account: PublicKey) async throws(WriteProblem) -> Event {
    if let shown = tabs?.session.writer, shown.account == account { return try await shown.signed(draft) }
    guard backend.accounts.contains(account) else { throw .readOnly }
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    writer.refreshKey()
    guard writer.signing == .key else { throw .readOnly }
    return try await writer.signed(draft)
  }
}
