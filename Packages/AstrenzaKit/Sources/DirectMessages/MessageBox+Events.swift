import Compose
import NostrKit
import RelayCore
import Store

// What "Show event" shows of a message. Two reads, so that nothing decrypted is handed out with the event.
extension MessageBox {
  /// The event it came in, encrypted as the relays have it, and those relays; nil for one the account wrote on this
  /// device until its own copy came back.
  public func event(of message: EventID, in conversation: Conversation) throws
    -> (event: Event, relays: Set<RelayURL>)?
  {
    guard case .event(let id) = source(of: message, in: conversation), let event = try store.event(id: id) else {
      return nil
    }
    return (event, try store.relays(seen: id))
  }

  /// What was in it, in the clear, for the user who asked to see it: never to be written or logged.
  public func decryptedEvent(of message: EventID, in conversation: Conversation) throws -> String? {
    switch source(of: message, in: conversation) {
    case .event(let id): try store.sealedMessage(of: id).flatMap { self.message(in: $0, of: id) }?.0.json
    case .outgoing: outgoing[message]?.message.json
    case nil: nil
    }
  }

  private func source(of message: EventID, in conversation: Conversation) -> Source? {
    conversations[conversation]?.first { $0.place.id == message }?.source
  }
}
