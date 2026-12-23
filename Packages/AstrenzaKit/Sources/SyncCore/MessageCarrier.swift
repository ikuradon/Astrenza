import NostrKit
import RelayCore

/// What brings wrapped messages to their people. The sync is one; its outbox keeps them until a relay took them.
public protocol MessageCarrier: AnyObject, Sendable {
  /// Where these people take messages, asked for now. Empty: they name no relay. Missing: nobody could say.
  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]]
  /// Takes a wrap for the relays of its receiver; one taken before is passed by. `NoMessageRelays`: they name none.
  func publish(wrap: Event) async throws
  /// Drops one no relay took.
  func discard(_ id: EventID) async
}

/// The person a wrap is for names no relay for messages any more.
public struct NoMessageRelays: Error {
  public init() {}
}
