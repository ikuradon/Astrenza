import Compose
import DirectMessages
import Foundation
import NostrCrypto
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
/// the sync stops. Without the account's private key or a remote signer it asks no relay for messages and opens nothing:
/// what it does then is for the names of the people other lists show (`people`).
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
  /// What a remote signer left closed, and that it is being asked (`MessagesModel+Signer`).
  var signerNotice: SignerNotice?
  var signerReads = false
  /// Counts the changes of the box: a conversation on screen reads it again after each.
  private(set) var changes = 0

  @ObservationIgnored let session: AccountSession
  @ObservationIgnored let people: MessagePeople
  /// One for all runs: it is read from the store once.
  @ObservationIgnored private(set) var box: MessageBox?
  @ObservationIgnored let clock: @MainActor () -> Int64
  @ObservationIgnored var sync: (any AccountSync)?
  @ObservationIgnored private(set) var lines: RelayLines
  /// The pulls of the list, and what the last one came to.
  let pulls: ListPulls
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
  /// How long that one waits, and the pull that waits for the next.
  @ObservationIgnored var round: PullRound?
  @ObservationIgnored var pulled: PullRound?
  @ObservationIgnored var olderLoading: Task<Void, Never>?
  /// How the outbox's wrapped messages stand.
  @ObservationIgnored var onTheirWay: [EventID: OutboxEntry.Status] = [:]
  @ObservationIgnored private(set) var opening: Task<Void, Never>?
  /// What is being sent, each on its own: a message does not wait for the relays another one's receiver is looked for on.
  @ObservationIgnored private var deliveries: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var deliveriesStarted = 0
  /// The box was let go of (`close`): nothing works with it until the next run.
  @ObservationIgnored private var isClosed = false
  /// For good: the account is being left.
  @ObservationIgnored private var isLeft = false
  /// Something may have come that nobody looked at.
  @ObservationIgnored private var hasUnopened = false
  /// The events looked at in this run.
  @ObservationIgnored private(set) var opened = 0
  /// The conversation on screen with its newest message in sight, and whether the app is behind another one.
  @ObservationIgnored private var inSight: Conversation?
  @ObservationIgnored private var isAway = false
  /// The list, and each conversation, that is on screen.
  @ObservationIgnored private var watching = 0
  /// The conversations opened, also those under another tab.
  @ObservationIgnored private let screens = NSHashTable<ConversationModel>.weakObjects()
  /// Hears that the messages are before the user's eyes.
  @ObservationIgnored var wasSeen: (() -> Void)?
  /// Hears of the account's own copy of a message before a relay has it.
  @ObservationIgnored var beforeOwnCopy: QuietCarrier.Word = { _ in }

  /// Events opened at once at most, each time something came: a stranger can send any number.
  static let openLimit = 1_000
  /// So many events in one run and older ones only come on a tap.
  static let loadsAloneLimit = 5_000

  init(
    session: AccountSession,
    clock: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.session = session
    people = MessagePeople(session: session)
    lines = RelayLines(session.pullHost)
    pulls = ListPulls(session.pullHost)
    self.clock = clock
    session.writer.keyGoes = { [weak self] in await self?.close() }
  }

  // MARK: - What shows

  /// Conversations the account or somebody it follows wrote in.
  var conversations: [ConversationSummary] { summaries.filter { !isRequest($0) } }

  var requests: [ConversationSummary] { summaries.filter(isRequest) }

  private func isRequest(_ summary: ConversationSummary) -> Bool {
    summary.isRequest(to: session.account, following: session.ownActivity.follows)
  }

  /// The tab's badge: conversations with something new. Requests have none.
  var unread: Int { conversations.count(where: \.isUnread) }

  // MARK: - Running

  func run() async {
    (sync, owed, looking, olderLoading, isReady) = (nil, nil, nil, nil, false)
    onTheirWay = [:]
    (lines, olderSpan, end, opened) = (RelayLines(session.pullHost), Self.firstOlderSpan, .loading, 0)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs(), !isLeft else { return }
      guard session.writer.canWrite else {
        problem = nil
        await close()
        return await readNames(by: read)
      }
      isClosed = false
      inputs = read
      let box = try box ?? session.messageBox()
      try await box.load()
      guard !isClosed else { return await box.close() }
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

  /// For an account that only reads. Its lists show people too, and ask `people` for them.
  private func readNames(by inputs: ProfileTimelineInputs) async {
    let states = Task { [people] in
      var wasReady = false
      for await state in await inputs.sync.states() {
        let isReady = Self.isReady(state)
        if isReady, !wasReady { people.look(with: inputs.sync) }
        wasReady = isReady
      }
    }
    defer { states.cancel() }
    for await batch in inputs.events { await people.received(batch) }
  }

  private func received(_ batch: [Event]) async {
    await people.received(batch)
    if batch.contains(where: { $0.kind == GiftWrap.kind || $0.kind == DirectMessage.oldKind }) { openWaiting() }
    if batch.contains(where: { $0.kind == RelayLists.messageRelayKind && $0.pubkey == session.account }) {
      await readReach()
      await lookAtNewRelays()
    }
  }

  /// The conversation on screen with its newest message in sight, or nil: what is in it is read, while the app is in
  /// front. Whoever left the app in a conversation did not see what comes there meanwhile.
  func show(_ conversation: Conversation?) async {
    inSight = conversation
    if (try? await box?.show(isAway ? nil : conversation)) == true { await refresh() }
  }

  func appLeft() async {
    isAway = true
    await show(inSight)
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
    guard opening == nil, !isClosed, let box, let cipher = session.writer.cipher else { return }
    opening = Task(priority: .utility) {
      await whileSignerReads { await openAll(in: box, by: cipher) }
      opening = nil
    }
  }

  /// Returns why the key or the signer could not be asked.
  private func openAll(in box: MessageBox, by cipher: any AccountSigner) async -> (any Error)? {
    var looked = 0
    do {
      while hasUnopened, looked < Self.openLimit {
        hasUnopened = false
        while looked < Self.openLimit {
          let count = try await box.openNext(by: cipher)
          guard count > 0 else { break }
          looked += count
          opened += count
          await refresh()
        }
      }
    } catch { return error }
    return nil
  }

  /// Returns once everything that came was looked at.
  func openedAll() async {
    openWaiting()
    await opening?.value
  }

  /// Brings what was written as far as it goes now. Without its relays known it would only learn that nobody answers.
  /// A task of its own: a screen that asked for it and closes meanwhile does not cut it off.
  func deliver() async {
    guard isReady, !isClosed, let box, let sync else { return }
    deliveriesStarted += 1
    let number = deliveriesStarted
    let carrier = QuietCarrier(sync, of: session.account, beforeOwnCopy: beforeOwnCopy)
    let delivery = Task {
      await box.deliver(by: session.writer.cipher, through: carrier)
      await refresh()
      deliveries[number] = nil
    }
    deliveries[number] = delivery
    await delivery.value
  }

  func opened(_ screen: ConversationModel) { screens.add(screen) }

  /// Lets go of the box, and shows nothing of it any more. When this returns nothing opens, seals or sends with it, and
  /// what a late screen still gives it is not written: another one may be made for the account, or what it kept be
  /// deleted. `isLeft`: no run opens another one here.
  func close(isLeft: Bool = false) async {
    isClosed = true
    if isLeft { self.isLeft = true }
    (isReady, sync, owed) = (false, nil, nil)
    opening?.cancel()
    for delivery in deliveries.values { delivery.cancel() }
    await opening?.value
    while let delivery = deliveries.values.first { await delivery.value }
    await box?.close()
    (box, summaries, isLoaded, signerNotice) = (nil, [], false, nil)
    if !isLeft { for screen in screens.allObjects { screen.forget() } }
    changes += 1
  }

  // MARK: - What the app says

  func appBecameActive() {
    isAway = false
    if watching > 0 { wasSeen?() }
    guard problem == nil else {
      Task { await run() }
      return
    }
    openWaiting()
    Task {
      await show(inSight)
      await deliver()
      await look(.recent)
    }
  }

  /// The list or a conversation is on screen, until the task is cancelled.
  func watch(every pause: Duration) async {
    watching += 1
    defer { watching -= 1 }
    if !isAway { wasSeen?() }
    while !Task.isCancelled {
      await deliver()
      await look(.recent)
      try? await Task.sleep(for: pause)
    }
  }
}
