import Compose
import NostrKit
import RelayCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

enum MessageLook: Int, Comparable {
  /// Every so often on screen: the wraps, from the relays they go to.
  case recent
  /// A launch and a pull: the messages of the old kind too.
  case deep

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which relays are asked for messages, and how far back (`RelayLines`). The wraps come from the relays of the account's
/// kind 10050, else from those it reads from. The old kind, whose events tell everybody who wrote to whom anyway, from
/// the relays the account reads from and, for what it wrote itself, from those it writes to, unless it reads its own read
/// relays only.
extension MessagesModel {
  /// A wrap is dated before it was made, and its writer's outbox tries for days: nothing dated further back can still
  /// come.
  nonisolated static let lead = GiftWrap.setBack + OutboxMachine.lifetime
  /// A launch asks so far back, the reader's way down the rest.
  static let firstSpan: Int64 = 30 * 86_400
  static let firstOlderSpan: Int64 = 30 * 86_400
  private static let olderStretches = 6
  private static let pages = 10
  private static let lookQuestions = 12
  private static let olderQuestions = 4
  /// Before Nostr: a stretch that would end earlier asks for everything.
  private static let beginning: Int64 = 1_577_836_800
  private static let oldRelays = 4
  private static let oldRelaysOnMobileData = 2

  private var inbox: [RelayURL] {
    if case .relays(let relays) = reach { return relays }
    return Array(readRelays.prefix(MessageRoutes.relayLimit))
  }

  private func questions(_ look: MessageLook) -> [QuerySpec] {
    func spec(_ relay: RelayURL, kind: Int, by authors: [PublicKey] = []) -> QuerySpec {
      let tags = authors.isEmpty ? ["p": [session.account.hex]] : [:]
      var spec = QuerySpec(authors: authors, kinds: [kind], tags: tags, pages: Self.pages)
      spec.relays = [relay]
      return spec
    }
    let wraps = inbox.map { spec($0, kind: GiftWrap.kind) }
    guard look == .deep else { return wraps }
    let limit = isOnMobileData ? Self.oldRelaysOnMobileData : Self.oldRelays
    return wraps + readRelays.prefix(limit).map { spec($0, kind: DirectMessage.oldKind) }
      + writeRelays.prefix(limit).map { spec($0, kind: DirectMessage.oldKind, by: [session.account]) }
  }

  private func ask(
    _ look: MessageLook, for stretch: RelayStretch, of sync: any AccountSync, until round: PullRound? = nil
  ) async -> RelayAnswer? {
    await lines.ask(questions(look), for: stretch, of: sync, until: round) { [weak self] in
      self?.sync === sync
    }
  }

  // MARK: - Relays

  /// The relays are known and can be asked.
  static func isReady(_ state: SyncState) -> Bool { state.paused == nil && state.discovery.phase == .finished }

  func follow(_ sync: any AccountSync) async {
    for await state in await sync.states() {
      guard self.sync === sync else { return }
      let known = Set(inbox + readRelays)
      readRelays = state.discovery.account?.inboxRelays ?? []
      writeRelays = session.settings.mode == .ownRelays ? readRelays : await sync.writeRelays()
      isOnMobileData = state.mobileData
      let wasReady = isReady
      isReady = Self.isReady(state)
      if !isReady, state.paused != nil, end == .loading { end = .more }
      guard isReady else { continue }
      if !wasReady {
        people.look(with: sync)
        Task { await deliver() }
      }
      follow(state.outbox)
      let hasNew = !known.isSuperset(of: inbox + readRelays)
      if hasNew { owed = .deep }
      // Not at every state: a relay that does not answer changes the state too.
      guard hasNew || !wasReady else { continue }
      if reach == .unknown { Task { await askForReach(sync) } }
      if let owed { Task { await look(owed) } }
    }
  }

  /// The newest kind 10050 this device holds.
  func readReach() async {
    guard let list = await session.writer.stored(.messageRelays) else { return }
    let relays = MessageRoutes.relays(in: list)
    reach = relays.isEmpty ? .nowhere : .relays(relays)
  }

  /// "Nowhere" only once the account's relays said so: a silent one may hold the list.
  private func askForReach(_ sync: any AccountSync) async {
    let newest = await sync.newest(.messageRelays)
    guard self.sync === sync else { return }
    switch newest {
    case .newest: await readReach()
    case .none: reach = .nowhere
    case .unknown: break
    }
  }

  /// The account's kind 10050 changed: relays it named first are asked as at a launch.
  func lookAtNewRelays() async {
    owed = .deep
    if isReady { Task { await look(.deep) } }
  }

  // MARK: - New messages

  /// Looks for new messages, one look at a time: one asked meanwhile runs after it. Without a relay or the network it
  /// is owed until there is one (`follow`).
  func look(_ asked: MessageLook) async {
    owed = max(owed ?? asked, asked)
    while let looking { await looking.value }
    guard let look = owed, isReady, let sync else { return }
    owed = nil
    let task = Task {
      let window = floor...max(clock(), floor)
      let stretch = RelayStretch(window: window, lead: Self.lead, questions: Self.lookQuestions)
      let pull = pulled
      // Until there is a message the list says whom it waits for.
      let round = pull ?? PullRound(session.pullHost, isPull: false, telling: opened == 0 ? pulls.first : nil)
      (self.round, pulled) = (round, nil)
      let answer = await ask(look, for: stretch, of: sync, until: round)
      // A pull goes on until what came is opened.
      if pull == nil { round.hear(.ended) }
      guard self.sync === sync else { return }
      pulls.first.end()
      if case .silent = answer { owed = max(owed ?? look, look) }
      openWaiting()
      if end == .loading, !olderRuns { end = .more }
      looking = nil
    }
    looking = task
    await task.value
  }

  /// A pull. It does not wait behind the look that runs, but until what came is opened, as long as a pull may take.
  /// While a signer still opens messages it says nothing: some of them may be new. A task of its own: SwiftUI cancels
  /// the refresh action's when the screen draws again.
  func pull() async {
    guard session.writer.canWrite else { return }
    session.refreshMutes()
    await Task {
      let pull = pulls.begin()
      let before = newest
      if pull.answer == nil {
        round?.hear(.ended)
        pulled = pull
        Task {
          await look(.deep)
          pulled = nil
          await openedAll()
          pull.hear(.ended)
        }
      }
      let answer = await pull.over()
      // The key on this device opens what came at once.
      if session.writer.signing == .key { await opening?.value }
      pulls.end(answer, hasNew: newest != before || opening != nil)
    }.value
  }

  private var newest: [Conversation: EventID] {
    Dictionary(summaries.map { ($0.conversation, $0.last.id) }) { first, _ in first }
  }

  // MARK: - Older messages

  private var olderRuns: Bool { olderLoading != nil }

  /// Older ones load by themselves where the list ends, but not a stranger's thousands, not on mobile data, and not when
  /// a signer's user may have to confirm each.
  var loadsAlone: Bool {
    !isOnMobileData && opened < Self.loadsAloneLimit && session.writer.signing == .key
  }

  /// The next older stretch, longer each time, until one brought something or there is none left. Whoever asks while it
  /// runs waits for the same.
  func loadOlder() async {
    if let olderLoading { return await olderLoading.value }
    guard let sync, isReady else { return }
    let task = Task {
      end = .loading
      let end = await older(sync)
      guard self.sync === sync else { return }
      self.end = end
      olderLoading = nil
    }
    olderLoading = task
    await task.value
  }

  private func older(_ sync: any AccountSync) async -> TimelineEnd {
    for _ in 0..<Self.olderStretches where floor > 0 {
      let since = floor - olderSpan > Self.beginning ? floor - olderSpan : 0
      let stretch = RelayStretch(window: since...(floor - 1), lead: 0, questions: Self.olderQuestions)
      switch await ask(.deep, for: stretch, of: sync) {
      case nil: return .more
      case .silent(let reason): return .failed(reason)
      case .asked(let second):
        if second == since { olderSpan *= 2 }
        floor = second
        let before = opened
        await openedAll()
        if opened > before { return floor > 0 ? .more : .exhausted }
      }
    }
    return floor > 0 ? .more : .exhausted
  }
}
