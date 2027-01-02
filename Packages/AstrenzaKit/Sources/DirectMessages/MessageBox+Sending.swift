import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import RelayCore
import SignerCore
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
    let stored = try storedOutgoing()
    for row in stored.lost { try store.removeOutgoing(row) }
    outgoing = stored.written
    for message in outgoing.values { add(message.message, at: message.message.event.createdAt, from: .outgoing) }
    try readOutbox(for: &outgoing)
  }

  /// `lost`: the rows of messages whose vault key is gone, and what it sealed with it.
  func storedOutgoing() throws -> (written: [EventID: Outgoing], lost: [String]) {
    var (written, lost): ([EventID: Outgoing], [String]) = ([:], [])
    for row in try store.outgoingMessages() {
      guard let record: Outgoing.Record = unsealed(row.sealed, as: Self.rowPrefix + row.id),
        let unsigned = try? UnsignedEvent(json: record.message),
        let message = try? DirectMessage(unsigned, for: account)
      else {
        lost.append(row.id)
        continue
      }
      written[message.id] = Outgoing(row: row.id, message: message, record: record)
    }
    return (written, lost)
  }

  /// Something the account wrote is still to be taken further. Asks the store alone.
  public nonisolated func hasUnsent() throws -> Bool { try !store.outgoingMessages().isEmpty }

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
    marks.read(conversation.name)
    do { try save(new) } catch {
      marks = before
      throw error
    }
    outgoing[message.id] = new
    add(message, at: createdAt, from: .outgoing)
    return message.id
  }

  private func save(_ message: Outgoing) throws {
    try checkOpen()
    try store.save(
      OutgoingMessage(id: message.row, sealed: try sealed(message.record, as: Self.rowPrefix + message.row)),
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
  /// now, without the key or the network, waits for the next call; so does everything once the task is cancelled.
  public func deliver(by signer: (any AccountSigner)?, through carrier: any MessageCarrier) async {
    try? readOutbox(for: &outgoing)
    for id in outgoing.keys where !busy.contains(id) { await dropIfTakenBack(id, through: carrier) }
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
        try? await handOver(id, by: signer, through: carrier)
        try? finish(id)
      } while owed.contains(id)
      // That may have come at every step that waited for somebody.
      await dropIfTakenBack(id, through: carrier)
      busy.remove(id)
    }
  }

  /// The account took it back with another app: who has none yet gets none.
  private func dropIfTakenBack(_ id: EventID, through carrier: any MessageCarrier) async {
    guard isTakenBack(id, by: account), let message = outgoing[id],
      (try? store.removeOutgoing(message.row)) != nil
    else { return }
    outgoing[id] = nil
    await discardWraps(of: message, through: carrier)
  }

  /// What the outbox says of the wraps it was handed.
  func readOutbox(for written: inout [EventID: Outgoing]) throws {
    guard !written.isEmpty else { return }
    let entries = try store.outbox(account: account).filter { $0.event.kind == GiftWrap.kind }
    let byID = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
    for (id, message) in written {
      let ids = message.record.wraps.values.compactMap { EventID(hex: $0.id) }
      written[id]?.entries = byID.filter { ids.contains($0.key) }
    }
  }

  /// Seals and wraps the message for everybody who has no wrap yet and takes messages somewhere.
  private func wrap(_ id: EventID, by signer: any AccountSigner, through carrier: any MessageCarrier) async throws {
    guard let message = outgoing[id]?.message, let missing = outgoing[id]?.missing, !missing.isEmpty else { return }
    let time = now()
    if let last = outgoing[id]?.lookedUp, (last..<last + Self.lookUpPause).contains(time) { return }
    outgoing[id]?.lookedUp = time
    let relays = await carrier.lookUpMessageRelays(of: missing)
    guard !Task.isCancelled else {
      // The question was cut short: that says nothing about anybody.
      outgoing[id]?.lookedUp = nil
      return
    }
    let reachable = missing.filter { relays[$0]?.isEmpty == false }
    let isLate = time - message.event.createdAt > Self.patience
    // One person nobody knows anything about does not hold up a group.
    let goesOn = !reachable.isEmpty || isLate
    var wraps: [String: Outgoing.Wrap] = [:]
    var notSigned: [PublicKey] = []
    do {
      for person in reachable where !isTakenBack(id, by: account) {
        wraps[person.hex] = try await wrapped(message, for: person, by: signer)
      }
    } catch  where !Task.isCancelled && !Self.waits(after: error, isLate: isLate) {
      notSigned = reachable.filter { wraps[$0.hex] == nil }
    } catch {
      // Those left are sealed the next time. What was made is kept: a signer's user may have confirmed each.
    }
    try change(id) { record in
      for person in missing where relays[person]?.isEmpty ?? goesOn {
        record.failures[person.hex] = relays[person] == nil ? .noAnswer : .takesNone
      }
      for person in notSigned { record.failures[person.hex] = .notSigned }
      record.wraps.merge(wraps) { known, _ in known }
    }
  }

  /// Whether nobody could be asked for the account's key, so that nothing was refused: a locked device has it again once
  /// it is unlocked, and a signer that cannot be reached may be back within the day.
  private static func waits(after error: any Error, isLate: Bool) -> Bool {
    switch error {
    case AccountKeyError.keychain: true
    case let failure as SignerFailure: (failure.wasNotReached || failure == .ended) && !isLate
    default: false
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
  private func handOver(
    _ id: EventID, by signer: (any AccountSigner)?, through carrier: any MessageCarrier
  ) async throws {
    for (person, wrap) in outgoing[id]?.record.wraps ?? [:] where !isTakenBack(id, by: account) {
      guard let event = wrap.event else { continue }
      do {
        try await carrier.publish(wrap: try Event(json: event))
        try change(id) { $0.wraps[person]?.event = nil }
      } catch is NoMessageRelays {
        try change(id) { record in
          record.wraps[person] = nil
          record.failures[person] = .takesNone
        }
      }
    }
    try readOutbox(for: &outgoing)
    guard let message = outgoing[id], message.isTaken, !message.message.conversation.people.isEmpty,
      !isTakenBack(id, by: account)
    else { return }
    if message.record.copy == nil {
      guard let signer, message.record.failures[account.hex] == nil else { return }
      do {
        let copy = try await wrapped(message.message, for: account, by: signer)
        try change(id) { $0.copy = copy }
      } catch let failure as SignerFailure where !Self.waits(after: failure, isLate: false) {
        // Not asked at every step from now on. The message stays readable on this device.
        try change(id) { $0.failures[account.hex] = .notSigned }
      }
    }
    guard let copy = outgoing[id]?.record.copy?.event else { return }
    try await carrier.publish(wrap: try Event(json: copy))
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

  /// A message came in another event too. What the account wrote is read from there from now on, on this device too.
  func came(again message: DirectMessage, in event: EventID) {
    guard let index = conversations[message.conversation]?.lastIndex(where: { $0.place.id == message.id }) else {
      return
    }
    if case .outgoing? = conversations[message.conversation]?[index].source {
      conversations[message.conversation]?[index].source = .event(event)
    } else {
      copies[message.id, default: []].insert(event)
    }
  }

  // MARK: - Not sent

  /// Starts over for everybody who did not get the message, with the relays they name now; `deliver` goes on.
  ///
  /// They get a new wrap: the date of the old one could be before what they still ask their relays for. The message in it
  /// is the same, so it shows once where the old one arrived after all.
  public func retry(_ id: EventID, through carrier: any MessageCarrier) async throws {
    guard let message = outgoing[id], message.hasFailed else { return }
    outgoing[id]?.lookedUp = nil
    let failed = message.record.wraps.compactMapValues { EventID(hex: $0.id) }
      .filter { message.entries[$0.value]?.status == .failed }
    // Before the outbox drops them: a wrap it does not know counts as sent.
    try change(id) { record in
      record.failures = [:]
      for person in failed.keys { record.wraps[person] = nil }
    }
    for wrap in failed.values { await carrier.discard(wrap) }
    try readOutbox(for: &outgoing)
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
    await discardWraps(of: message, through: carrier)
  }

  private func discardWraps(of message: Outgoing, through carrier: any MessageCarrier) async {
    for wrap in message.record.wraps.values.compactMap({ EventID(hex: $0.id) }) { await carrier.discard(wrap) }
  }
}
