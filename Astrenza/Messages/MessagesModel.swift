import Compose
import DirectMessages
import Foundation
import NostrKit
import Observation
import RelayCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// The account's direct messages (docs/spec.md, "Direct messages"): what its box holds by conversation, what is asked
/// for of its relays (`MessagesModel+Relays`), and the opening of what they send, a few at a time in the background.
///
/// `run()` runs while the tab is hidden too, since the tab's badge counts, and returns when the task is cancelled or
/// the sync stops.
@MainActor @Observable
final class MessagesModel {
  /// Where others reach the account (its kind 10050).
  enum Reach: Equatable {
    /// Its relays did not say yet.
    case unknown
    case nowhere
    case relays([RelayURL])
  }

  /// Every conversation but those with muted people, the newest first.
  private(set) var summaries: [ConversationSummary] = []
  /// What the box holds is read.
  private(set) var isLoaded = false
  var reach = Reach.unknown
  /// What the list's end row says.
  var end = TimelineEnd.loading
  /// Set when this device's store or Keychain could not be read.
  private(set) var problem: String?
  /// Counts the changes of the box: a conversation on screen reads it again after each.
  private(set) var changes = 0

  @ObservationIgnored let session: AccountSession
  @ObservationIgnored let people: MessagePeople
  /// One for all runs: it is read from the store once.
  @ObservationIgnored private(set) var box: MessageBox?
  @ObservationIgnored let clock: @MainActor () -> Int64
  @ObservationIgnored var sync: (any AccountSync)?
  @ObservationIgnored private let patience: Duration
  @ObservationIgnored private(set) var lines: RelayLines
  /// How far back the relays were asked.
  @ObservationIgnored var floor: Int64 = 0
  @ObservationIgnored var olderSpan = MessagesModel.firstOlderSpan
  /// The account's read and write relays, for the messages of the old kind and, without a kind 10050, for all.
  @ObservationIgnored var readRelays: [RelayURL] = []
  @ObservationIgnored var writeRelays: [RelayURL] = []
  @ObservationIgnored var isReady = false
  @ObservationIgnored var isOnMobileData = false
  /// The look that waits for a relay or for its turn, and the one that runs.
  @ObservationIgnored var owed: MessageLook?
  @ObservationIgnored var looking: Task<Void, Never>?
  @ObservationIgnored var olderLoading: Task<Void, Never>?
  /// How the outbox's wrapped messages stand.
  @ObservationIgnored var onTheirWay: [EventID: OutboxEntry.Status] = [:]
  @ObservationIgnored private var opening: Task<Void, Never>?
  /// Something may have come that nobody looked at.
  @ObservationIgnored private var hasUnopened = false
  /// The events looked at in this run.
  @ObservationIgnored private(set) var opened = 0

  /// Events opened at once at most, each time something came: a stranger can send any number.
  private static let openLimit = 1_000
  /// So many events in one run and older ones only come on a tap.
  static let loadsAloneLimit = 5_000

  init(
    session: AccountSession, patience: Duration = .seconds(3),
    clock: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.session = session
    people = MessagePeople(session: session)
    self.patience = patience
    lines = RelayLines(patience: patience)
    self.clock = clock
  }

  // MARK: - What shows

  /// Conversations with people the account follows, or that it wrote in.
  var conversations: [ConversationSummary] { summaries.filter { !isRequest($0) } }

  /// The others: anybody can write to anybody.
  var requests: [ConversationSummary] { summaries.filter(isRequest) }

  private func isRequest(_ summary: ConversationSummary) -> Bool {
    let people = summary.conversation.people
    return !summary.isAnswered && !people.isEmpty && !people.contains(where: session.ownActivity.follows.contains)
  }

  /// The tab's badge: conversations with something new. Requests have none.
  var unread: Int { conversations.count(where: \.isUnread) }

  // MARK: - Running

  func run() async {
    (sync, owed, looking, olderLoading, isReady) = (nil, nil, nil, nil, false)
    onTheirWay = [:]
    (lines, olderSpan, end, opened) = (RelayLines(patience: patience), Self.firstOlderSpan, .loading, 0)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
      let box = try box ?? session.messageBox()
      try await box.load()
      self.box = box
      problem = nil
    } catch {
      // A locked device: `appBecameActive` runs it again.
      problem = String(localized: "Your messages could not be read on this device. Unlock it and try again.")
      return
    }
    guard !Task.isCancelled else { return }
    sync = inputs.sync
    floor = max(clock() - Self.firstSpan, 0)
    await readReach()
    await refresh()
    isLoaded = true
    openWaiting()
    let states = Task { await self.follow(inputs.sync) }
    defer { states.cancel() }
    owed = .deep
    for await batch in inputs.events { await received(batch) }
  }

  private func received(_ batch: [Event]) async {
    await people.received(batch)
    if batch.contains(where: { $0.kind == GiftWrap.kind || $0.kind == DirectMessage.oldKind }) { openWaiting() }
    if batch.contains(where: { $0.kind == RelayLists.messageRelayKind && $0.pubkey == session.account }) {
      await readReach()
      await lookAtNewRelays()
    }
  }

  /// The conversation on screen with its newest message in sight, or nil: what is in it is read.
  func show(_ conversation: Conversation?) async {
    if (try? await box?.show(conversation)) == true { await refresh() }
  }

  func refresh() async {
    guard let box else { return }
    let new = await box.summaries(without: session.mutes.rules.people)
    if new != summaries { summaries = new }
    changes += 1
  }

  /// Opens what came, in the background and the newest first. The key may be missing or not to be asked now: what is
  /// left is opened after the next look, or when the app comes to the front.
  func openWaiting() {
    hasUnopened = true
    guard opening == nil, let box, session.writer.canWrite, let cipher = session.writer.cipher else { return }
    opening = Task(priority: .utility) {
      var looked = 0
      while hasUnopened, looked < Self.openLimit {
        hasUnopened = false
        while looked < Self.openLimit, let count = try? await box.openNext(by: cipher), count > 0 {
          looked += count
          opened += count
          await refresh()
        }
      }
      opening = nil
    }
  }

  /// Returns once everything that came was looked at.
  func openedAll() async {
    openWaiting()
    await opening?.value
  }

  // MARK: - What the app says

  func appBecameActive() {
    guard problem == nil else {
      Task { await run() }
      return
    }
    openWaiting()
    Task {
      await deliver()
      await look(.recent)
    }
  }

  /// The list or a conversation is on screen, until the task is cancelled.
  func watch(every pause: Duration) async {
    while !Task.isCancelled {
      await deliver()
      await look(.recent)
      try? await Task.sleep(for: pause)
    }
  }

  /// A pull.
  func pull() async { await Task { await look(.deep) }.value }
}
