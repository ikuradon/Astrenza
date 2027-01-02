import Foundation
import HomeTimeline
import NostrKit
import Observation
import Sync
import SyncCore
import TimelineSources
import ZapCore

/// A post's detail: `run()` shows the conversation the store holds (`PostThreadFeed`), then asks the relays for what is
/// missing (`PostDetailModel+Relays.swift`). Everything they bring reaches the screen from the store, as rows of the
/// timeline's list (`PostThreadRows`). Lives with the tabs like a pushed profile (`AccountTabsModel`), so another tab or
/// a screen pushed over it does not end it.
@MainActor @Observable
final class PostDetailModel {
  /// The post asked for; a repost's detail is its original's, and an article's goes by its address.
  let named: PostName
  let source: PostThreadSource
  let rows: PostThreadRows
  /// What the post got in zaps, once a receipt was found that counts.
  var zaps: ZapTotal?
  /// Set when the store could not be read.
  private(set) var problem: String?
  @ObservationIgnored let session: AccountSession
  /// Where the address that named the post says it is (NIP-19).
  @ObservationIgnored let hints: NoteHints?
  /// No detail but the list of who did something with the post, over the list that asked for it (`PostPeople`): it opens
  /// here as soon as the store was read, and the relays are not asked for the conversation.
  @ObservationIgnored let people: PostPeopleStart?
  /// Kept over a restart of the sync: the store stays, and its reads go on counting.
  @ObservationIgnored private(set) var feed: PostThreadFeed?
  @ObservationIgnored private(set) var sync: (any AccountSync)?
  /// The sync's: nothing is asked for by itself then, and only the usual relays are.
  @ObservationIgnored private(set) var isMobileData = false
  @ObservationIgnored private(set) var isPaused = false

  /// How the conversation is asked for; `nil` until this run began to.
  @ObservationIgnored var walk: ConversationWalk?
  /// What runs for it, by number, until the run ends.
  @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var lastTask = 0
  /// Those of them that ask relays.
  @ObservationIgnored private var questions: Set<Int> = []
  /// The pull that waits for them.
  @ObservationIgnored var pull: PullRound?
  @ObservationIgnored private var runs = 0
  @ObservationIgnored var wake: Task<Void, Never>?
  /// The people whose relays were asked for because a reply of theirs was found.
  @ObservationIgnored var learned: Set<PublicKey> = []
  /// When relays were last asked for the newest replies, and until when what they have is known, in seconds.
  @ObservationIgnored var lastAsked: Int64 = 0
  @ObservationIgnored var knownUntil: Int64 = 0
  @ObservationIgnored private var news: Task<Void, Never>?
  /// How often they are asked again while the screen is open. Tests set it.
  @ObservationIgnored var newsInterval = Duration.seconds(30)
  @ObservationIgnored var lowPower = LowPower.shared
  /// Relays are to be asked for what people did with the post.
  @ObservationIgnored private var actsAreDue = false
  /// Until when the reactions the relays have are known, in seconds.
  @ObservationIgnored var reactionsKnownUntil: Int64 = 0
  /// The reactions of which relays were asked whether they were taken back.
  @ObservationIgnored var deletionsAsked: Set<EventID> = []
  /// The zaps are to be added up, and the count that runs.
  @ObservationIgnored var zapsAreDue = false
  @ObservationIgnored var counting: Task<Void, Never>?
  /// Stored batches that came while the conversation was read.
  @ObservationIgnored private var unread: [Event] = []
  @ObservationIgnored private var isReading = false

  init(session: AccountSession, post: PostName, hints: NoteHints? = nil, people: PostPeopleStart? = nil) {
    self.session = session
    self.hints = hints
    self.people = people
    named = post
    source = PostThreadSource(links: session.links, mutes: session.mutes.rules, own: session.ownActivity) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    source.opensWarnings = { AppPreferences.shared.opensWarnings }
    session.writer.petnames.follow(source)
    rows = PostThreadRows(source, host: .display(pulls: session.pullHost))
    rows.refreshAction = { [weak self] pull in await self?.refresh(until: pull) ?? false }
    rows.askAgain = { [weak self] in self?.askAgain() }
    rows.openReactions = { [weak self] in self?.openReactions(at: $0) }
    rows.openEmojiSet = { [weak session] in session?.writer.showingEmojiSet = EmojiSetAddress(set: $0) }
  }

  convenience init(session: AccountSession, post: EventID, people: PostPeopleStart? = nil) {
    self.init(session: session, post: .id(post), people: people)
  }

  /// Relays are asked now.
  var asking: Bool { rows.status == .looking }

  // MARK: The screen

  func appeared() {
    rows.start()
    news?.cancel()
    news = Task { [weak self] in
      while !Task.isCancelled, let interval = self?.newsInterval {
        self?.askForNews()
        try? await Task.sleep(for: interval)
      }
    }
  }

  func disappeared() {
    rows.stop()
    news?.cancel()
    news = nil
  }

  // MARK: Run

  func run() async {
    endTasks()
    runs += 1
    let run = runs
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    guard !Task.isCancelled, run == runs else { return }
    let sync = inputs.sync
    feed = feed ?? PostThreadFeed(store: inputs.store)
    self.sync = sync
    // A new run may have begun when this one sees that it is over.
    defer { if run == runs { endTasks() } }
    // First, so the detail opens with them.
    await readReactions()
    await reload()
    if let people, !Task.isCancelled { openPeople(from: people) }
    let first = await HomeTimelineModel.firstState(sync)
    guard !Task.isCancelled else { return }
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let states = Task { await self.follow(sync, from: first) }
    begin()
    defer {
      states.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events { received(batch) }
  }

  /// Mobile data mode reaches the resolvers, and the relays are asked again when the network comes back.
  private func follow(_ sync: any AccountSync, from first: SyncState) async {
    var before = first
    (isMobileData, isPaused) = (first.mobileData, first.paused != nil)
    for await state in await sync.states() {
      (isMobileData, isPaused) = (state.mobileData, state.paused != nil)
      if state.resolveNetwork != before.resolveNetwork {
        source.setMobileData(state.mobileData, picturesWait: state.picturesWait)
      }
      if before.paused == .networkPathDown, state.paused != .networkPathDown { begin() }
      before = state
    }
  }

  /// Work of this run: it ends with it. `asks`: it asks relays, which a pull does anew.
  func start(asks: Bool = false, _ work: @escaping @MainActor () async -> Void) {
    lastTask += 1
    let number = lastTask
    if asks { questions.insert(number) }
    tasks[number] = Task {
      await work()
      tasks[number] = nil
      if questions.remove(number) != nil { questionEnded() }
    }
  }

  /// A pull is over once everybody asked answered or was given up.
  func questionEnded() {
    if questions.isEmpty, !asking { pull?.hear(.ended) }
  }

  private func endTasks() {
    for task in tasks.values { task.cancel() }
    wake?.cancel()
    (sync, walk, wake) = (nil, nil, nil)
    (tasks, questions, isReading, unread) = ([:], [], false, [])
    pull?.hear(.ended)
    pull = nil
  }

  func isCurrent(_ sync: any AccountSync) -> Bool { self.sync === sync && !Task.isCancelled }

  // MARK: The store

  /// What the store took. A page of replies comes in many batches: those that come while one is read wait together.
  private func received(_ batch: [Event]) {
    unread += batch
    guard !isReading else { return }
    isReading = true
    start { [self] in
      while !unread.isEmpty, !Task.isCancelled {
        let batch = unread
        unread = []
        await feed?.learn(batch)
        source.takeProfiles(in: batch)
        if source.reactions.touches(batch) { await readReactions() }
        if hasReceipt(batch) { start { await self.countZaps() } }
        guard source.touches(batch) else { continue }
        source.noteDeletions(in: batch)
        await reload()
      }
      if !Task.isCancelled { isReading = false }
    }
  }

  /// Reads the conversation from the store again. `anew`: for a pull, which lets go of what has ended.
  func reload(anew: Bool = false) async {
    guard let feed else { return }
    do {
      let limit = walk?.limit ?? ConversationWalk.posts
      source.take(try await feed.read(named, mutes: source.mutes, limit: limit, anew: anew))
      problem = nil
    } catch {
      problem = Self.readProblem
    }
    guard !Task.isCancelled else { return }
    // Of a repost, once the post it is of is known.
    if let opened = source.thread?.opened.id, source.reactions.post != opened { await readReactions() }
    if let stored = source.stored { handle(.stored(stored)) }
    askForDueActs()
  }

  private static let readProblem = String(localized: "The post could not be read from this device's store.")

  /// The account's mutes changed: what shows dims now, and collapses at the next pull.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    Task {
      await readReactions()
      await reload()
    }
  }

  /// Pull to refresh: the mutes as of now, then the relays, which are asked anew when they are being asked already: those
  /// that answered before the pull would not answer it. What comes after it shows as without a pull. While the store
  /// cannot be read nobody is asked, and `false` is returned: what they send could not be shown.
  private func refresh(until pull: PullRound) async -> Bool {
    let rules = session.refreshMutes()
    if rules.version > source.mutes.version { source.setMutes(rules) }
    source.reactions.sortAgain()
    await readReactions()
    await reload(anew: true)
    source.settleMutes()
    guard walk != nil, problem == nil, pull.answer == nil else { return problem == nil }
    for question in questions { tasks.removeValue(forKey: question)?.cancel() }
    questions = []
    self.pull = pull
    begin(.pull)
    await pull.over()
    await readReactions()
    await reload()
    return problem == nil
  }

  /// Asks the relays for everything the conversation lacks.
  func begin(_ input: ConversationWalk.Input = .begin) {
    if people == nil {
      if walk == nil { walk = ConversationWalk() }
      // As the walk does: a pull may have ended the question where these people read.
      learned = []
      handle(input)
      if let stored = source.stored { handle(.stored(stored)) }
    }
    actsAreDue = true
    askForDueActs()
  }

  /// Once it is known who wrote the post.
  private func askForDueActs() {
    guard actsAreDue, let sync, source.openedAuthor != nil else { return }
    actsAreDue = false
    start(asks: true) { await self.askForReactions(on: sync) }
    start(asks: true) { await self.askForZaps(sync) }
    guard people == nil else { return }
    start(asks: true) { await self.askForQuotes(on: sync) }
    if let article = source.openedName?.address { start(asks: true) { await self.askForNewest(article, on: sync) } }
  }
}
