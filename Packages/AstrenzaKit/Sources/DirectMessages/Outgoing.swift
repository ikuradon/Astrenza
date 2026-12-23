import Compose
import NostrKit
import StoreCore

/// A message the account wrote and is not done with: one that did not reach everybody, or whose own copy did not come
/// back from the store yet.
struct Outgoing {
  /// A wrap for one person. `event`: its JSON, until the outbox has it.
  struct Wrap: Codable, Hashable {
    let id: String
    var event: String?
  }

  enum Reason: String, Codable {
    case takesNone, noAnswer, notSigned
  }

  /// What is kept, sealed: a relaunch goes on from it, with the same wraps, so nothing is sent twice. People by their
  /// key in hex.
  struct Record: Codable, Hashable {
    let message: String
    var wraps: [String: Wrap] = [:]
    /// The one for the account itself, for its other devices. Made when somebody has the message, or its date could be
    /// too old by then for those devices to ask for it.
    var copy: Wrap?
    var failures: [String: Reason] = [:]
  }

  private enum Standing {
    case sent, waiting
    case failed(MessageFailure)
  }

  /// What the store keeps it under.
  let row: String
  let message: DirectMessage
  var record: Record
  /// The outbox's entries of its wraps, as the store had them last. One it handed over and does not find has been sent.
  var entries: [EventID: OutboxEntry] = [:]
  /// When its people's relays were asked for last.
  var lookedUp: Int64?

  /// Everybody it is for; the account itself for a note to itself.
  var people: [PublicKey] {
    message.conversation.people.isEmpty ? [message.author] : message.conversation.people
  }

  /// The people nobody made a wrap for yet.
  var missing: [PublicKey] { people.filter { record.wraps[$0.hex] == nil && record.failures[$0.hex] == nil } }

  /// Whether an event is the account's own wrap of it.
  func isCopy(_ event: EventID) -> Bool {
    record.copy?.id == event.hex || record.wraps[message.author.hex]?.id == event.hex
  }

  /// A relay of somebody took it.
  var isTaken: Bool {
    people.contains { if case .sent = standing(of: $0) { true } else { false } }
  }

  var hasFailed: Bool { if case .failed = delivery { true } else { false } }

  var delivery: MessageDelivery {
    var failed: [PublicKey] = []
    var failure: MessageFailure?
    for person in people {
      switch standing(of: person) {
      case .sent: continue
      case .waiting: return .waiting
      case .failed(let reason):
        failed.append(person)
        failure = failure ?? reason
      }
    }
    return failure.map { .failed(failed, $0, nobodyGotIt: failed.count == people.count) } ?? .sent
  }

  private func standing(of person: PublicKey) -> Standing {
    switch record.failures[person.hex] {
    case .takesNone: return .failed(.takesNone)
    case .noAnswer: return .failed(.noAnswer)
    case .notSigned: return .failed(.notSigned)
    case nil: break
    }
    guard let wrap = record.wraps[person.hex], wrap.event == nil, let id = EventID(hex: wrap.id) else {
      return .waiting
    }
    guard let entry = entries[id] else { return .sent }
    switch entry.status {
    case .sent: return .sent
    case .waiting: return .waiting
    case .failed:
      let refusal = entry.relays.first { $0.reason != nil }
      return .failed(.refused(refusal?.relay ?? entry.relays.first?.relay, refusal?.reason))
    }
  }
}
