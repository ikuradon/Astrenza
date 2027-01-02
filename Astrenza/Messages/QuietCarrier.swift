import NostrKit
import RelayCore
import SyncCore

/// Brings the account's messages to their people like the sync it stands before, and says `beforeOwnCopy` of the
/// account's own copy before a relay has it: a push server that announces messages would tell its writer of it
/// (docs/spec.md, "Push servers").
final class QuietCarrier: MessageCarrier {
  typealias Word = @MainActor @Sendable (EventID) async -> Void

  private let account: PublicKey
  private let carrier: any MessageCarrier
  private let beforeOwnCopy: Word

  init(_ carrier: any MessageCarrier, of account: PublicKey, beforeOwnCopy: @escaping Word) {
    (self.carrier, self.account, self.beforeOwnCopy) = (carrier, account, beforeOwnCopy)
  }

  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    await carrier.lookUpMessageRelays(of: people)
  }

  func publish(wrap: Event) async throws {
    if MessageRoutes.receiver(of: wrap) == account { await beforeOwnCopy(wrap.id) }
    try await carrier.publish(wrap: wrap)
  }

  func discard(_ id: EventID) async { await carrier.discard(id) }
}
