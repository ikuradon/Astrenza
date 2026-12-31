import AccountKeys
import Compose
import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import Store

/// The direct messages of one account (docs/spec.md, "Direct messages"): opened from the events in its store, kept
/// sealed beside them, and handed out by conversation.
///
/// In memory it holds who, when and the first words of every message, never the whole texts: those are read for the
/// conversation on screen. An actor of its own, so that opening thousands holds up nothing else. What goes wrong here is
/// said without a word of any message.
public actor MessageBox {
  /// The first characters of a text, for the list.
  static let previewLength = 200
  static let settingsName = "messages"
  /// Sealed messages read at once at a launch.
  private static let loadedAtOnce = 300

  /// What a message's text is read from.
  enum Source: Hashable {
    case event(EventID)
    /// What the account wrote, until its own copy came back.
    case outgoing
  }

  /// A message in memory.
  struct Entry {
    let place: MessagePlace
    let author: PublicKey
    let preview: String
    /// The name it gives a group (`DirectMessage.subject`).
    let subject: String?
    let isOld: Bool
    var source: Source
  }

  /// What is kept of a message, sealed: the message as it was sent, and the time it is shown at.
  struct Kept: Codable {
    let time: Int64
    let event: String
  }

  /// What no relay knows, sealed as one: conversations by their name (`Conversation.name`).
  struct Marks: Codable {
    /// When the account's messages were first opened on this device. Nobody starts with all they ever got as new.
    var since: Int64
    /// The conversations that have something new: who wrote it, by their key in hex, and when they did last.
    var unread: [String: [String: Int64]] = [:]
    /// Texts written and not sent.
    var drafts: [String: String] = [:]
    /// Events a remote signer did not open, by their id in hex, and that it is not asked any more (`SignerReading`).
    var refused: [String]?
    var stopped: SignerReading.Stop?
  }

  public nonisolated let account: PublicKey
  let store: GRDBStore
  let vault: MessageVault
  let now: @Sendable () -> Int64
  /// Oldest first.
  var conversations: [Conversation: [Entry]] = [:]
  /// One message may come in several wraps.
  var known: Set<EventID> = []
  /// What the account wrote and is not done with yet, by the message's id (`MessageBox+Sending`).
  var outgoing: [EventID: Outgoing] = [:]
  /// Those being brought on their way now, and those with something new to look at meanwhile.
  var busy: Set<EventID> = []
  var owed: Set<EventID> = []
  var marks: Marks
  var questions = SignerQuestions()
  private var isLoaded = false
  private var isClosed = false
  /// What is on screen: nothing new there is unread.
  private var onScreen: Conversation?

  public init(
    account: PublicKey, store: GRDBStore, vault: MessageVault,
    now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.account = account
    self.store = store
    self.vault = vault
    self.now = now
    marks = Marks(since: now())
  }

  /// Nothing is written any more, whoever still holds this box: another one may be made for the account now, or what it
  /// kept be deleted.
  public func close() { isClosed = true }

  /// Deletes what was decrypted for the account on this device, its drafts and what it wrote and nobody has yet. The
  /// events stay, so with the account's key all that was received can be opened again.
  public static func forget(_ account: PublicKey, in store: GRDBStore) throws {
    try store.forgetMessages(settings: settingsName, account: account)
  }

  // MARK: - What is kept

  /// Reads what was kept, once. What this device's key does not open any more is opened again from its event.
  public func load() throws {
    guard !isLoaded else { return }
    (conversations, known, outgoing) = ([:], [], [:])
    if let kept = try storedMarks() {
      marks = kept
    } else {
      // Kept at once: what comes while the app is closed is new at the next launch.
      try save()
    }
    var stale: [EventID] = []
    var last: EventID?
    while true {
      let batch = try store.sealedMessages(after: last, limit: Self.loadedAtOnce)
      guard !batch.isEmpty else { break }
      last = batch.last?.event
      for (event, sealed) in batch {
        guard let (message, time) = message(in: sealed, of: event) else {
          stale.append(event)
          continue
        }
        guard known.insert(message.id).inserted else { continue }
        conversations[message.conversation, default: []].append(Self.entry(message, at: time, from: .event(event)))
      }
    }
    for conversation in conversations.keys { conversations[conversation]?.sort { $0.place < $1.place } }
    try store.forgetOpened(stale)
    try loadOutgoing()
    isLoaded = true
  }

  private func storedMarks() throws -> Marks? {
    try store.accountSettings(name: Self.settingsName, account: account)
      .flatMap { unsealed($0, as: Self.settingsName) }
  }

  /// What is lost when the store of an account that is not shown is deleted: its messages that somebody did not get, one
  /// for a group too, and its drafts. Reads no message.
  public func unsent() throws -> (messages: Int, drafts: Int) {
    var written = try storedOutgoing().written
    try readOutbox(for: &written)
    return (written.values.count { $0.delivery != .sent }, try storedMarks()?.drafts.count ?? 0)
  }

  func message(in sealed: Data, of event: EventID) -> (DirectMessage, Int64)? {
    guard let kept: Kept = unsealed(sealed, as: event.hex), let unsigned = try? UnsignedEvent(json: kept.event),
      let message = try? DirectMessage(unsigned, for: account)
    else { return nil }
    return (message, kept.time)
  }

  func unsealed<Value: Decodable>(_ sealed: Data, as name: String) -> Value? {
    vault.open(sealed, as: name).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
  }

  func sealed(_ value: some Encodable, as name: String) throws -> Data {
    try vault.seal(try JSONEncoder().encode(value), as: name)
  }

  /// Writes these with the marks as they are now.
  func save(_ opened: [OpenedMessage] = []) throws {
    try checkOpen()
    try store.save(
      opened, settings: try sealed(marks, as: Self.settingsName), name: Self.settingsName, account: account)
  }

  func checkOpen() throws {
    if isClosed { throw CancellationError() }
  }

  /// False: it is known already.
  @discardableResult
  func add(_ message: DirectMessage, at time: Int64, from source: Source) -> Bool {
    guard known.insert(message.id).inserted else {
      if case .event = source { copyCame(back: message, as: source) }
      return false
    }
    let entry = Self.entry(message, at: time, from: source)
    var entries = conversations[message.conversation] ?? []
    entries.insert(entry, at: entries.partitioningIndex { $0.place > entry.place })
    conversations[message.conversation] = entries
    return true
  }

  private static func entry(_ message: DirectMessage, at time: Int64, from source: Source) -> Entry {
    Entry(
      place: MessagePlace(time: time, id: message.id), author: message.author,
      preview: DirectMessage.line(message.text, previewLength), subject: message.subject, isOld: message.isOld,
      source: source)
  }
}

// Opening what came.
extension MessageBox {
  /// Opens the next events nobody looked at, `count` at most and the newest first, and returns how many it looked at.
  /// Anybody can send thousands, so the caller asks again as often as it wants to. Throws what the key or the signer
  /// says when it cannot be asked: what was opened before is kept, and the rest is opened later, as when the task is
  /// cancelled. A signer that is somewhere else is asked about one event, and not about every one (`askNext`).
  public func openNext(_ count: Int = 20, by cipher: any AccountSigner) async throws -> Int {
    guard !cipher.mayTakeLong else { return try await askNext(cipher) ? 1 : 0 }
    let events = try store.unopenedMessages(account: account, limit: count)
    var found: [(event: EventID, message: Result<DirectMessage, MessageProblem>)] = []
    var failure: (any Error)?
    for event in events {
      do {
        try Task.checkCancellation()
        found.append((event.id, .success(try await message(in: event, by: cipher))))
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
  func message(in event: Event, by cipher: any AccountSigner) async throws -> DirectMessage {
    if let own = outgoing.values.first(where: { $0.isCopy(event.id) }) { return own.message }
    return try await GiftWrap.open(event, by: cipher)
  }

  /// In one step with the write: a message shows only once its text can be read.
  func takeIn(_ found: [(event: EventID, message: Result<DirectMessage, MessageProblem>)]) throws {
    guard !found.isEmpty else { return }
    let before = (conversations, known, marks)
    if let refused = marks.refused {
      let left = refused.filter { id in !found.contains { $0.event.hex == id } }
      marks.refused = left.isEmpty ? nil : left
    }
    do {
      try save(
        found.map { event, message in
          switch message {
          case .success(let message): try keep(message, from: event)
          case .failure(let problem): OpenedMessage(event: event, result: .none(problem: problem.name))
          }
        })
    } catch {
      (conversations, known, marks) = before
      throw error
    }
  }

  /// Takes a message in and seals it. Its time is its writer's word: one from the future shows as it came, or it would
  /// stay above everything for good.
  private func keep(_ message: DirectMessage, from event: EventID) throws -> OpenedMessage {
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
      marks.unread[name] = later.isEmpty ? nil : later
      return
    }
    let answered = conversations[message.conversation]?.last { $0.author == account }?.place.time
    guard time > marks.since, answered.map({ $0 < time }) ?? true, onScreen != message.conversation else { return }
    let writer = message.author.hex
    marks.unread[name, default: [:]][writer] = max(marks.unread[name]?[writer] ?? time, time)
  }
}

// What is shown.
extension MessageBox {
  /// Every conversation, the newest first, without the people the account mutes: a conversation with one of them alone
  /// is left out, and in a group what they wrote, also from what is new.
  public func summaries(without muted: Set<PublicKey>) -> [ConversationSummary] {
    conversations.compactMap { conversation, entries in
      guard !Self.isLeftOut(conversation, muted), let last = entries.last(where: { !muted.contains($0.author) })
      else { return nil }
      let new = (marks.unread[conversation.name] ?? [:]).compactMap { writer, time in
        PublicKey(hex: writer).flatMap { muted.contains($0) ? nil : (writer: $0, time: time) }
      }
      return ConversationSummary(
        conversation: conversation,
        subject: Self.subject(of: conversation, entries, without: muted),
        last: shown(last, text: last.preview),
        isUnread: !new.isEmpty,
        new: new.compactMap { NewMessage(by: $0.writer, at: $0.time, in: entries) }
          .sorted { ($0.time, $0.event) < ($1.time, $1.event) },
        writers: Set(entries.map(\.author)).subtracting(muted),
        hasFailed: outgoing.values.contains { $0.message.conversation == conversation && $0.hasFailed })
    }.sorted { $0.last.place > $1.last.place }
  }

  /// What a group is called: anybody in it can name it with a message, and the newest name counts (NIP-17). Nil when it
  /// has none, or the newest took it away, and for a conversation with one person, who has a name.
  public func subject(of conversation: Conversation, without muted: Set<PublicKey>) -> String? {
    Self.subject(of: conversation, conversations[conversation] ?? [], without: muted)
  }

  private static func subject(of conversation: Conversation, _ entries: [Entry], without muted: Set<PublicKey>)
    -> String?
  {
    guard conversation.isGroup else { return nil }
    let named = entries.last { $0.subject != nil && !muted.contains($0.author) }
    return named?.subject.flatMap { $0.isEmpty ? nil : $0 }
  }

  private static func isLeftOut(_ conversation: Conversation, _ muted: Set<PublicKey>) -> Bool {
    !conversation.people.isEmpty && conversation.people.allSatisfy(muted.contains)
  }

  /// The newest `count` messages of a conversation, oldest first, and whether this device has older ones.
  public func messages(
    of conversation: Conversation, newest count: Int, without muted: Set<PublicKey>
  ) throws -> (messages: [ShownMessage], hasOlder: Bool) {
    let entries = (conversations[conversation] ?? []).filter { !muted.contains($0.author) }
    let shown = try entries.suffix(count).compactMap { entry -> ShownMessage? in
      guard let text = try text(of: entry) else { return nil }
      return self.shown(entry, text: text)
    }
    return (shown, entries.count > count)
  }

  private func shown(_ entry: Entry, text: String) -> ShownMessage {
    ShownMessage(
      author: entry.author, text: text, place: entry.place, isOld: entry.isOld,
      delivery: outgoing[entry.place.id]?.delivery ?? .sent)
  }

  private func text(of entry: Entry) throws -> String? {
    switch entry.source {
    case .event(let event): try store.sealedMessage(of: event).flatMap { message(in: $0, of: event) }?.0.text
    case .outgoing: outgoing[entry.place.id]?.message.text
    }
  }

  /// The conversation on screen, or nil: everything in it is read. True when something in it was new.
  @discardableResult
  public func show(_ conversation: Conversation?) throws -> Bool {
    onScreen = conversation
    guard let conversation, marks.unread.removeValue(forKey: conversation.name) != nil else { return false }
    try save()
    return true
  }

  /// How many events gave no message, by why.
  public nonisolated func problems() throws -> [MessageProblem: Int] {
    let counts = try store.messageProblems()
    return Dictionary(
      uniqueKeysWithValues: MessageProblem.allCases.compactMap { problem in counts[problem.name].map { (problem, $0) } }
    )
  }

  // MARK: - Drafts

  public func draft(of conversation: Conversation) -> String { marks.drafts[conversation.name] ?? "" }

  /// An empty text removes the draft. Private keys are left out of it, as of a post's.
  public func saveDraft(_ text: String, of conversation: Conversation) throws {
    let kept = DraftTags.withoutPrivateKeys(text)
    guard kept != draft(of: conversation) else { return }
    marks.drafts[conversation.name] = kept.isEmpty ? nil : kept
    try save()
  }
}

extension Conversation {
  /// What its marks are kept under.
  var name: String { people.map(\.hex).joined(separator: ",") }
}

extension MessageProblem {
  /// The word the store keeps.
  var name: String {
    switch self {
    case .unreadable: "unreadable"
    case .wrongSender: "wrongSender"
    case .foreign: "foreign"
    case .unknownKind: "unknownKind"
    }
  }
}

extension Array {
  /// The first index whose element satisfies `isAfter`, in an array where every one after it does too.
  func partitioningIndex(where isAfter: (Element) -> Bool) -> Int {
    var (low, high) = (startIndex, endIndex)
    while low < high {
      let middle = low + (high - low) / 2
      if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
