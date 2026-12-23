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
  private static let settingsName = "messages"

  /// A message in memory. `event`: what it is read from again.
  struct Entry {
    let place: MessagePlace
    let author: PublicKey
    let preview: String
    let isOld: Bool
    let event: EventID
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
    /// The newest message of each conversation that has something new.
    var unread: [String: Int64] = [:]
    /// Texts written and not sent.
    var drafts: [String: String] = [:]
  }

  public nonisolated let account: PublicKey
  let store: GRDBStore
  let vault: MessageVault
  let now: @Sendable () -> Int64
  /// Oldest first.
  private(set) var conversations: [Conversation: [Entry]] = [:]
  /// One message may come in several wraps.
  private var known: Set<EventID> = []
  var marks: Marks
  private var isLoaded = false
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

  // MARK: - What is kept

  /// Reads what was kept, once. What this device's key does not open any more is opened again from its event.
  public func load() throws {
    guard !isLoaded else { return }
    if let kept: Marks = try store.accountSettings(name: Self.settingsName, account: account)
      .flatMap({ unsealed($0, as: Self.settingsName) })
    {
      marks = kept
    }
    var stale: [EventID] = []
    try store.forEachSealedMessage { event, sealed in
      if let (message, time) = message(in: sealed, of: event) {
        add(message, at: time, from: event)
      } else {
        stale.append(event)
      }
    }
    try store.forgetOpened(stale)
    isLoaded = true
  }

  private func message(in sealed: Data, of event: EventID) -> (DirectMessage, Int64)? {
    guard let kept: Kept = unsealed(sealed, as: event.hex), let unsigned = try? UnsignedEvent(json: kept.event),
      let message = try? DirectMessage(unsigned, for: account)
    else { return nil }
    return (message, kept.time)
  }

  private func unsealed<Value: Decodable>(_ sealed: Data, as name: String) -> Value? {
    vault.open(sealed, as: name).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
  }

  func sealed(_ value: some Encodable, as name: String) throws -> Data {
    try vault.seal(try JSONEncoder().encode(value), as: name)
  }

  /// Writes these with the marks as they are now.
  func save(_ opened: [OpenedMessage] = []) throws {
    try store.save(
      opened, settings: try sealed(marks, as: Self.settingsName), name: Self.settingsName, account: account)
  }

  /// False: it is known already.
  @discardableResult
  func add(_ message: DirectMessage, at time: Int64, from event: EventID) -> Bool {
    guard known.insert(message.id).inserted else { return false }
    let entry = Entry(
      place: MessagePlace(time: time, id: message.id), author: message.author, preview: Self.preview(message.text),
      isOld: message.isOld, event: event)
    var entries = conversations[message.conversation] ?? []
    entries.insert(entry, at: entries.partitioningIndex { $0.place > entry.place })
    conversations[message.conversation] = entries
    return true
  }

  private static func preview(_ text: String) -> String {
    text.prefix(previewLength).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  // MARK: - Opening

  /// Opens the next events nobody looked at, `count` at most and the newest first, and returns how many it looked at.
  /// Anybody can send thousands, so the caller asks again as often as it wants to. Throws what the key or the signer
  /// says when it cannot be asked: what was opened before is kept, and the rest is opened later.
  public func openNext(_ count: Int = 20, by cipher: any AccountSigner) async throws -> Int {
    let events = try store.unopenedMessages(account: account, limit: count)
    var opened: [OpenedMessage] = []
    var failure: (any Error)?
    for event in events {
      do {
        opened.append(try keep(try await GiftWrap.open(event, by: cipher), from: event.id))
      } catch let problem as MessageProblem {
        opened.append(OpenedMessage(event: event.id, result: .none(problem: problem.name)))
      } catch {
        failure = error
        break
      }
    }
    if !opened.isEmpty { try save(opened) }
    if let failure { throw failure }
    return events.count
  }

  /// Takes a message in and seals it. Its time is its writer's word: one from the future shows as it came, or it would
  /// stay above everything for good.
  private func keep(_ message: DirectMessage, from event: EventID) throws -> OpenedMessage {
    let time = min(message.event.createdAt, now())
    if add(message, at: time, from: event) { note(message, at: time) }
    let kept = Kept(time: time, event: message.json)
    return OpenedMessage(event: event, result: .sealed(try sealed(kept, as: event.hex)))
  }

  /// A message that just came is new, unless the account wrote something after it, on this device or another.
  private func note(_ message: DirectMessage, at time: Int64) {
    let name = message.conversation.name
    if message.author == account {
      if let unread = marks.unread[name], unread <= time { marks.unread[name] = nil }
      return
    }
    let answered = conversations[message.conversation]?.last { $0.author == account }?.place.time
    guard time > marks.since, answered.map({ $0 < time }) ?? true, onScreen != message.conversation else { return }
    marks.unread[name] = max(marks.unread[name] ?? time, time)
  }

  // MARK: - What is shown

  /// Every conversation, the newest first, without the people the account mutes: a conversation with one of them alone
  /// is left out, and in a group what they wrote.
  public func summaries(without muted: Set<PublicKey>) -> [ConversationSummary] {
    conversations.compactMap { conversation, entries in
      guard !Self.isLeftOut(conversation, muted), let last = entries.last(where: { !muted.contains($0.author) })
      else { return nil }
      return ConversationSummary(
        conversation: conversation,
        last: ShownMessage(author: last.author, text: last.preview, place: last.place, isOld: last.isOld),
        isUnread: marks.unread[conversation.name] != nil, isAnswered: entries.contains { $0.author == account })
    }.sorted { $0.last.place > $1.last.place }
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
      return ShownMessage(author: entry.author, text: text, place: entry.place, isOld: entry.isOld)
    }
    return (shown, entries.count > count)
  }

  private func text(of entry: Entry) throws -> String? {
    try store.sealedMessage(of: entry.event).flatMap { message(in: $0, of: entry.event) }?.0.text
  }

  /// The conversation on screen, or nil: everything in it is read.
  public func show(_ conversation: Conversation?) throws {
    onScreen = conversation
    guard let conversation, marks.unread.removeValue(forKey: conversation.name) != nil else { return }
    try save()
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
