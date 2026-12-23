import NostrKit
import RelayCore

/// What brings wrapped messages to their people. The sync is one; its outbox keeps them until a relay took them.
public protocol MessageCarrier: AnyObject, Sendable {
  /// Where these people take messages, asked for now. Empty: they name no relay. Missing: nobody could say.
  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]]
  /// Takes the wraps, each for the relays of its receiver. One taken before is passed by.
  func publish(wraps: [Event]) async throws
  /// One no relay took starts over, or is dropped.
  func retry(_ id: EventID) async
  func discard(_ id: EventID) async
}
