import Compose
import DirectMessages
import Foundation
import NostrKit
import Observation
import StoreCore
import TimelineSources

/// A conversation on screen: its newest messages, older ones as the reader goes up, and the text being written.
///
/// The screen keeps its distance to the newest message whatever is added above. So while the reader is further up
/// nothing changes at or below what they read: what comes meanwhile is `held` until they go back down. And while the list
/// moves nothing goes in at all, since keeping the distance would end the movement.
@MainActor @Observable
final class ConversationModel {
  static let page = 40

  let conversation: Conversation
  @ObservationIgnored let messages: MessagesModel
  private(set) var shown: [ShownMessage] = []
  /// What a group is called.
  private(set) var subject: String?
  private(set) var isLoaded = false
  /// This device has older ones than those shown.
  private(set) var hasOlder = false
  /// So many came that do not show yet.
  private(set) var held = 0
  var text = ""
  private(set) var isSending = false
  /// Counts the jumps to the newest message the screen is asked for.
  private(set) var jumps = 0
  @ObservationIgnored private var count = ConversationModel.page
  /// The newest message is in sight, so everything is read.
  @ObservationIgnored private(set) var isAtEnd = true
  @ObservationIgnored private var isOnScreen = false
  @ObservationIgnored private var isMoving = false
  /// The text kept for it was read: nothing is kept over it before.
  @ObservationIgnored private var knowsDraft = false
  /// The number of the last read: one that ends after a later one began has nothing to say.
  @ObservationIgnored private var reads = 0

  init(_ conversation: Conversation, messages: MessagesModel) {
    self.conversation = conversation
    self.messages = messages
    subject = messages.summaries.first { $0.conversation == conversation }?.subject
    messages.opened(self)
  }

  var account: PublicKey { messages.session.account }
  var canWrite: Bool { messages.session.writer.canWrite }
  var canSend: Bool { !isSending && !text.allSatisfy(\.isWhitespace) }

  // MARK: - On screen

  /// While it is on screen: what comes shows and is read, and the relays are asked for more.
  func run() async {
    isOnScreen = true
    await read()
    await messages.watch(every: .seconds(30))
  }

  func disappeared() async {
    (isOnScreen, isMoving) = (false, false)
    await keepDraft()
    await messages.show(nil)
  }

  func keepDraft() async {
    guard knowsDraft || !text.isEmpty else { return }
    try? await messages.box?.saveDraft(text, of: conversation)
  }

  /// The key was taken away: nothing of the messages stays here, or the draft would be kept again once the key is back.
  func forget() {
    // What a read under way finds does not show any more.
    reads += 1
    (shown, subject, text, knowsDraft) = ([], nil, "", false)
  }

  private func readDraft(from box: MessageBox) async {
    guard !knowsDraft else { return }
    let draft = await box.draft(of: conversation)
    guard box === messages.box else { return }
    knowsDraft = true
    if text.isEmpty { text = draft }
  }

  func moved(toEnd isAtEnd: Bool) async {
    guard isAtEnd != self.isAtEnd else { return }
    self.isAtEnd = isAtEnd
    await read()
  }

  /// The list began to move, under a finger or by itself, or came to rest.
  func moving(_ isMoving: Bool) async {
    guard isMoving != self.isMoving else { return }
    self.isMoving = isMoving
    if !isMoving { await read() }
  }

  /// Reads the messages again: something came, or the reader went on.
  func read() async {
    guard let box = messages.box else {
      // The key was taken away: nothing of it stays on the screen.
      if !canWrite { shown = [] }
      return
    }
    await readDraft(from: box)
    if isOnScreen { await messages.show(isAtEnd ? conversation : nil) }
    reads += 1
    let (read, wanted, muted) = (reads, count + held, messages.session.mutes.rules.people)
    let named = await box.subject(of: conversation, without: muted)
    guard let page = try? await box.messages(of: conversation, newest: wanted, without: muted), read == reads
    else { return }
    if named != subject { subject = named }
    isLoaded = true
    hasOlder = page.hasOlder
    guard !isAtEnd || isMoving, let first = shown.first, let last = shown.last else {
      held = 0
      if shown != page.messages { shown = page.messages }
      return
    }
    held = page.messages.count { $0.place > last.place }
    guard !isMoving else { return }
    let new = changed(by: page.messages, above: first)
    if new != shown { shown = new }
  }

  /// What shows to a reader further up: those shown stay, each as it is now ("Sending…" ends), with older ones above
  /// them. One that was not sent leaves when the user deletes it. One that its writer took back leaves once the reader is
  /// down again: what goes above them would move what they read.
  private func changed(by newest: [ShownMessage], above first: ShownMessage) -> [ShownMessage] {
    guard let since = newest.first?.place else { return [] }
    let now = Dictionary(uniqueKeysWithValues: newest.map { ($0.id, $0) })
    return newest.filter { $0.place < first.place }
      + shown.compactMap { message in
        if case .failed = message.delivery, message.place >= since { return now[message.id] }
        return now[message.id] ?? message
      }
  }

  /// Shows what came while the reader was further up.
  func showNewest() async {
    isAtEnd = true
    await read()
    jumps += 1
  }

  /// The reader came near the oldest message shown, and this device has older ones.
  func showOlder() async {
    guard hasOlder else { return }
    count = shown.count + Self.page
    await read()
  }

  // MARK: - Writing

  func send() async {
    guard canSend else { return }
    isSending = true
    let sent = text
    if await messages.send(sent, to: conversation) {
      // Typed on meanwhile: that is the next message's.
      text = text == sent ? "" : text
      await showNewest()
    }
    isSending = false
  }
}
