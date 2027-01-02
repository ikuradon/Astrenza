import Compose
import NostrCrypto
import NostrKit
import Store

// Opening what came.
extension MessageBox {
  /// Opens the next events nobody looked at, `count` at most and the newest first, and returns how many it looked at.
  /// Anybody can send thousands, so the caller asks again as often as it wants to. Throws what the key or the signer
  /// says when it cannot be asked: what was opened before is kept, and the rest is opened later, as when the task is
  /// cancelled. A signer that is somewhere else is asked about one event, and not about every one (`askNext`).
  public func openNext(_ count: Int = 20, by cipher: any AccountSigner) async throws -> Int {
    guard !cipher.mayTakeLong else { return try await askNext(cipher) ? 1 : 0 }
    let events = try store.unopenedMessages(account: account, limit: count)
    var found: [(event: EventID, content: Result<WrapContent, MessageProblem>)] = []
    var failure: (any Error)?
    for event in events {
      do {
        try Task.checkCancellation()
        found.append((event.id, .success(try await content(of: event, by: cipher))))
      } catch let problem as MessageProblem {
        found.append((event.id, .failure(problem)))
      } catch {
        failure = error
        break
      }
    }
    try takeIn(found)
    if let failure { throw failure }
    return events.count
  }

  /// Nobody decrypts the account's own copy of what it wrote on this device: a signer would be asked twice for each.
  func content(of event: Event, by cipher: any AccountSigner) async throws -> WrapContent {
    if let own = outgoing.values.first(where: { $0.isCopy(event.id) }) { return .message(own.message) }
    return try await GiftWrap.content(of: event, by: cipher)
  }

  /// In one step with the write: a message shows only once its text can be read.
  func takeIn(_ found: [(event: EventID, content: Result<WrapContent, MessageProblem>)]) throws {
    guard !found.isEmpty else { return }
    let before = (conversations, known, copies, marks, takenBack)
    if let refused = marks.refused {
      let left = refused.filter { id in !found.contains { $0.event.hex == id } }
      marks.refused = left.isEmpty ? nil : left
    }
    do {
      try save(
        found.flatMap { event, content in
          switch content {
          case .success(.message(let message)): [try keep(message, from: event)]
          case .success(.deletion(let deletion)): try keep(deletion, from: event)
          case .failure(let problem): [OpenedMessage(event: event, result: .none(problem: problem.name))]
          }
        })
    } catch {
      (conversations, known, copies, marks, takenBack) = before
      throw error
    }
  }

  /// Takes a message in and seals it. Its time is its writer's word: one from the future shows as it came, or it would
  /// stay above everything for good.
  private func keep(_ message: DirectMessage, from event: EventID) throws -> OpenedMessage {
    guard !isTakenBack(message.id, by: message.author) else { return Self.takenBack(event) }
    let time = min(message.event.createdAt, now())
    if add(message, at: time, from: .event(event)) { note(message, at: time) }
    let kept = Kept(time: time, event: message.json)
    return OpenedMessage(event: event, result: .sealed(try sealed(kept, as: event.hex)))
  }

  /// A message that just came is new, unless the account wrote something after it, on this device or another.
  private func note(_ message: DirectMessage, at time: Int64) {
    let name = message.conversation.name
    if message.author == account {
      let later = marks.unread[name]?.filter { $0.value > time } ?? [:]
      guard !later.isEmpty else { return marks.read(name) }
      marks.unread[name] = later
      let since = marks.unreadSince?[name]?.mapValues { max($0, time + 1) }
      marks.unreadSince?[name] = since
      return
    }
    let answered = conversations[message.conversation]?.last { $0.author == account }?.place.time
    guard time > marks.since, answered.map({ $0 < time }) ?? true, onScreen != message.conversation else { return }
    let writer = message.author.hex
    let last = marks.unread[name]?[writer]
    let first = last.map { marks.unreadSince?[name]?[writer] ?? $0 } ?? time
    marks.unread[name, default: [:]][writer] = max(last ?? time, time)
    if marks.unreadSince == nil { marks.unreadSince = [:] }
    marks.unreadSince?[name, default: [:]][writer] = min(first, time)
  }
}

// What its writer took back (`MessageDeletion`): it is gone here too, whether it came before or comes later.
extension MessageBox {
  /// Only its writer can: what somebody else says of a message changes nothing.
  func isTakenBack(_ message: EventID, by writer: PublicKey) -> Bool {
    takenBack[writer]?.contains(message) == true
  }

  /// The deletion is kept sealed like a message: one that comes after it, or again, is left out at every launch.
  private func keep(_ deletion: MessageDeletion, from event: EventID) throws -> [OpenedMessage] {
    takenBack[deletion.author, default: []].formUnion(deletion.messages)
    let kept = Kept(time: min(deletion.event.createdAt, now()), event: deletion.json)
    return [OpenedMessage(event: event, result: .sealed(try sealed(kept, as: event.hex)))]
      + leaveOut(takenBackBy: deletion.author)
  }

  /// Takes them out of the conversations. Their texts are not kept any more: what it returns says so of the events they
  /// came in.
  func leaveOut(takenBackBy writer: PublicKey) -> [OpenedMessage] {
    var events: [EventID] = []
    for (conversation, entries) in conversations
    where writer == account || conversation.people.contains(writer) {
      let gone = entries.filter { $0.author == writer && isTakenBack($0.place.id, by: writer) }
      guard !gone.isEmpty else { continue }
      let left = entries.filter { entry in !gone.contains { $0.place == entry.place } }
      conversations[conversation] = left.isEmpty ? nil : left
      forgetNew(of: writer, in: conversation)
      events += gone.compactMap { if case .event(let event) = $0.source { event } else { nil } }
      events += gone.flatMap { copies.removeValue(forKey: $0.place.id) ?? [] }
    }
    return events.map(Self.takenBack)
  }

  private static func takenBack(_ event: EventID) -> OpenedMessage {
    OpenedMessage(event: event, result: .none(problem: "takenBack"))
  }

  /// What is new of somebody who took a message back is what is left of it.
  private func forgetNew(of writer: PublicKey, in conversation: Conversation) {
    let name = conversation.name
    guard let last = marks.unread[name]?[writer.hex] else { return }
    let first = marks.unreadSince?[name]?[writer.hex] ?? last
    let left = conversations[conversation]?.last {
      $0.author == writer && $0.place.time >= first && $0.place.time <= last
    }
    marks.unread[name]?[writer.hex] = left?.place.time
    if marks.unread[name]?.isEmpty == true { marks.read(name) }
  }
}
