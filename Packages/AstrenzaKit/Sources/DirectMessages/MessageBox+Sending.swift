import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

// What the account writes: it shows at once, is sealed for each person on their own, and is with the outbox from then
// on. Every step is kept before the next one, so a relaunch goes on where the app ended, and nothing is sent twice.
extension MessageBox {
  /// Relays that do not answer are asked again after this many seconds.
  private static let lookUpPause: Int64 = 30
  /// How long a message waits for word of where its receiver takes messages.
  private static let patience: Int64 = 86_400
  private static let rowPrefix = "outgoing/"

  func loadOutgoing() throws {
    for row in try store.outgoingMessages() {
      guard let record: Outgoing.Record = unsealed(row.sealed, as: Self.rowPrefix + row.id),
        let unsigned = try? UnsignedEvent(json: record.message),
        let message = try? DirectMessage(unsigned, for: account)
      else {
        // The vault's key is gone, and what it sealed with it.
        try store.removeOutgoing(row.id)
        continue
      }
      outgoing[message.id] = Outgoing(row: row.id, message: message, record: record)
      add(message, at: message.event.createdAt, from: .outgoing)
    }
    try readOutbox()
  }

  // MARK: - Writing

  /// Takes a message to a conversation: it shows from now on, and `deliver` sends it. Nothing is taken when this throws.
  /// Its draft is gone with it.
  @discardableResult
  public func write(_ text: String, to conversation: Conversation) throws -> EventID {
    let time = now()
    let last = conversations[conversation]?.last?.place.time ?? 0
    // After the one before, also when both came within a second or that one's writer has a fast clock.
    var createdAt = last >= time && last < time + Self.lookUpPause ? last + 1 : time
    var message = try DirectMessage(text, to: conversation, by: account, createdAt: createdAt)
    while known.contains(message.id) {
      createdAt += 1
      message = try DirectMessage(text, to: conversation, by: account, createdAt: createdAt)
    }
    let new = Outgoing(row: UUID().uuidString, message: message, record: Outgoing.Record(message: message.json))
    let before = marks
    marks.drafts[conversation.name] = nil
    marks.unread[conversation.name] = nil
    do { try save(new) } catch {
      marks = before
      throw error
    }
    outgoing[message.id] = new
    add(message, at: createdAt, from: .outgoing)
    return message.id
  }

  private func save(_ message: Outgoing) throws {
    try store.save(
      OutgoingMessage(
        id: message.row, isHandedOver: message.record.isHandedOver,
        sealed: try sealed(message.record, as: Self.rowPrefix + message.row)),
      settings: try sealed(marks, as: Self.settingsName), name: Self.settingsName, account: account)
  }

  /// Keeps the changed record, then goes on with it.
  private func change(_ id: EventID, _ body: (inout Outgoing.Record) -> Void) throws {
    guard var changed = outgoing[id] else { return }
    body(&changed.record)
    guard changed.record != outgoing[id]?.record else { return }
    try save(changed)
    outgoing[id] = changed
  }

  // MARK: - Sending

  /// Brings everything the account wrote as far as it goes now. Call it after `write` and `retry`, whenever the outbox
  /// says something new of a wrap, and every so often: relays that did not answer are asked again. What cannot be done
  /// now, without the key or the network, waits for the next call.
  public func deliver(by signer: (any AccountSigner)?, through carrier: any MessageCarrier) async {
    try? readOutbox()
    for id in outgoing.values.sorted(by: { $0.message.event.createdAt < $1.message.event.createdAt }).map(\.message.id)
    {
      // One run for each: another one meanwhile would make a second wrap for the same person.
      guard busy.insert(id).inserted else {
        owed.insert(id)
        continue
      }
      repeat {
        owed.remove(id)
        if let signer { try? await wrap(id, by: signer, through: carrier) }
        try? await handOver(id, through: carrier)
        try? finish(id)
      } while owed.contains(id)
      busy.remove(id)
    }
  }

  /// What the outbox says of the wraps it was handed.
  private func readOutbox() throws {
    guard !outgoing.isEmpty else { return }
    let entries = try store.outbox(account: account).filter { $0.event.kind == GiftWrap.kind }
    let byID = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
    for (id, message) in outgoing {
      let ids = message.record.wraps.values.compactMap { EventID(hex: $0.id) }
      outgoing[id]?.entries = byID.filter { ids.contains($0.key) }
    }
  }

  /// Seals and wraps the message for everybody who has no wrap yet and takes messages somewhere. With everybody's wraps
  /// comes the account's own copy, so that the key is asked once.
  private func wrap(_ id: EventID, by signer: any AccountSigner, through carrier: any MessageCarrier) async throws {
    guard let message = outgoing[id]?.message, let missing = outgoing[id]?.missing, !missing.isEmpty else { return }
    let time = now()
    if let last = outgoing[id]?.lookedUp, (last..<last + Self.lookUpPause).contains(time) { return }
    outgoing[id]?.lookedUp = time
    let relays = await carrier.lookUpMessageRelays(of: missing)
    let reachable = missing.filter { relays[$0]?.isEmpty == false }
    // One person nobody knows anything about does not hold up a group.
    let goesOn = !reachable.isEmpty || time - message.event.createdAt > Self.patience
    var wraps: [String: Outgoing.Wrap] = [:]
    var copy = outgoing[id]?.record.copy
    var isRefused = false
    do {
      for person in reachable { wraps[person.hex] = try await wrapped(message, for: person, by: signer) }
      if copy == nil, !reachable.isEmpty, !message.conversation.people.isEmpty {
        copy = try await wrapped(message, for: account, by: signer)
      }
    } catch AccountKeyError.keychain {
      // A locked device: the key is there again once it is unlocked.
      return
    } catch {
      isRefused = true
    }
    try change(id) { record in
      for person in missing where relays[person]?.isEmpty ?? goesOn {
        record.failures[person.hex] = relays[person] == nil ? .noAnswer : .takesNone
      }
      guard !isRefused else {
        for person in reachable { record.failures[person.hex] = .notSigned }
        return
      }
      record.wraps.merge(wraps) { known, _ in known }
      record.copy = copy
    }
  }

  private func wrapped(
    _ message: DirectMessage, for person: PublicKey, by signer: any AccountSigner
  ) async throws -> Outgoing.Wrap {
    let draft = try await GiftWrap.seal(message, for: person, by: signer, now: now())
    let seal = try await signer.sign(draft)
    // What signs may be another app: nothing is sent under anybody else's name, or with another text.
    guard draft.isSigned(as: seal, by: account) else { throw AccountKeyError.wrongAccount }
    let wrap = try GiftWrap.wrap(seal, for: person, now: now())
    return Outgoing.Wrap(id: wrap.id.hex, event: wrap.rawJSONString)
  }

  /// Gives the outbox the wraps it does not have. The account's own copy only once somebody has the message: its other
  /// devices would show one that was never sent.
  private func handOver(_ id: EventID, through carrier: any MessageCarrier) async throws {
    if let wraps = outgoing[id]?.record.wraps.values.compactMap(\.event), !wraps.isEmpty {
      try await carrier.publish(wraps: try wraps.map { try Event(json: $0) })
      try change(id) { record in
        for person in record.wraps.keys { record.wraps[person]?.event = nil }
      }
      try readOutbox()
    }
    guard outgoing[id]?.isTaken == true, let copy = outgoing[id]?.record.copy?.event else { return }
    try await carrier.publish(wraps: [try Event(json: copy)])
    try change(id) { $0.copy?.event = nil }
  }

  /// A message everybody got whose own copy is kept like any other is done.
  private func finish(_ id: EventID) throws {
    guard let message = outgoing[id], message.delivery == .sent, message.record.copy?.event == nil,
      case .event = entry(of: message)?.source
    else { return }
    try store.removeOutgoing(message.row)
    outgoing[id] = nil
  }

  private func entry(of message: Outgoing) -> Entry? {
    conversations[message.message.conversation]?.last { $0.place.id == message.message.id }
  }

  /// The account's own copy was opened: from now on the message is read from it, on this device too.
  func copyCame(back message: DirectMessage, as source: Source) {
    guard outgoing[message.id] != nil,
      let index = conversations[message.conversation]?.lastIndex(where: { $0.place.id == message.id })
    else { return }
    conversations[message.conversation]?[index].source = source
  }

  // MARK: - Not sent

  /// Starts over for everybody who did not get the message, with the relays they name now; `deliver` goes on.
  public func retry(_ id: EventID, through carrier: any MessageCarrier) async throws {
    guard let message = outgoing[id], message.hasFailed else { return }
    outgoing[id]?.lookedUp = nil
    try change(id) { $0.failures = [:] }
    let failed = message.record.wraps.filter { _, wrap in
      EventID(hex: wrap.id).flatMap { message.entries[$0] }?.status == .failed
    }
    guard !failed.isEmpty else { return }
    _ = await carrier.lookUpMessageRelays(of: failed.keys.compactMap(PublicKey.init(hex:)))
    for wrap in failed.values.compactMap({ EventID(hex: $0.id) }) { await carrier.retry(wrap) }
    try readOutbox()
  }

  /// Drops a message nobody got.
  public func discard(_ id: EventID, through carrier: any MessageCarrier) async throws {
    guard let message = outgoing[id], !busy.contains(id), case .failed(_, _, nobodyGotIt: true) = message.delivery
    else {
      return
    }
    try store.removeOutgoing(message.row)
    outgoing[id] = nil
    known.remove(id)
    let conversation = message.message.conversation
    conversations[conversation]?.removeAll { $0.place.id == id }
    if conversations[conversation]?.isEmpty == true { conversations[conversation] = nil }
    for wrap in message.record.wraps.values.compactMap({ EventID(hex: $0.id) }) { await carrier.discard(wrap) }
  }
}
