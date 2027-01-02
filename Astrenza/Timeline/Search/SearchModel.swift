import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import ResolverCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// The Search tab (docs/spec.md, "Search and hashtags"). What is typed is looked for on this device alone: people, then
/// posts. Relays get the words when the reader asks for it, and a private key goes nowhere: it is taken out of the field
/// as soon as it can be told. `run()` lives with the tabs, so the results stay while another tab shows.
///
/// A search in one list (`list`) is the same on a screen of its own: posts alone, and of that list.
@MainActor @Observable
final class SearchModel {
  /// What a text or a row opens on the tab's own stack.
  enum Target: Hashable {
    case profile(PublicKey)
    case post(PostName, NoteHints)
    case hashtag(String)
  }

  /// The relays and the words shown.
  enum Asking: Equatable {
    case notAsked
    case running(SearchRelays)
    /// `unanswered`: some said nothing, so finding nothing does not mean there is nothing.
    case ended(SearchRelays, unanswered: Bool)
  }

  /// A NIP-05 address asked from its domain.
  enum Lookup: Equatable {
    case running
    case failed(String)
  }

  var text = "" { didSet { if text != oldValue { typed() } } }
  private(set) var term = SearchTerm.empty
  /// A private key was in the field.
  private(set) var keyRefused = false
  /// Private keys taken out of a field so far. Each one ends the field it was typed in: the same one shown again would
  /// still have the key in it.
  var keysTaken = 0
  let source: SearchSource
  /// The list it stays in; `nil`: the Search tab.
  let list: SearchedList?
  /// The account's sync runs, so relays can be asked.
  private(set) var isReady = false
  /// This device's store is read for the words, and more may show.
  var isReading = false
  /// More people than the first few.
  var showsEveryone = false
  var asking = Asking.notAsked
  private(set) var lookup: Lookup?
  /// Set when the store could not be read.
  var problem: String?
  /// The relay being entered, and why the last one was not taken.
  var newRelay = "" { didSet { if newRelay != oldValue { relayRefusal = nil } } }
  var relayRefusal: String?
  /// Pushes a screen on the tab's stack (`AccountTabsModel`).
  @ObservationIgnored var open: (Target) -> Void = { _ in }
  /// The stored posts go on below this one.
  var below: TimelineCursor?
  /// The account's search list (kind 10007).
  private(set) var searchList: Event?
  /// Where the person whose posts are searched writes.
  private(set) var personsRelays: [RelayURL] = []
  @ObservationIgnored let session: AccountSession
  /// How long the typing rests before the store is read.
  @ObservationIgnored private let pause: Duration
  @ObservationIgnored private(set) var feed: SearchFeed?
  @ObservationIgnored private(set) var sync: (any AccountSync)?
  /// Nothing can be read until the next run: this one could not start.
  @ObservationIgnored private(set) var hasNoStore = false
  /// The words whose results are listed.
  @ObservationIgnored var listed: SearchWords?
  /// How strongly what is listed was folded: the settings may say something else by now.
  @ObservationIgnored var folding: SyncSettings.SpamFolding?
  /// Reads the people and the first posts, then the store on until the page is full: what the relays find waits for the
  /// former alone.
  @ObservationIgnored var reading: Task<Void, Never>?
  @ObservationIgnored var filling: Task<Void, Never>?
  /// What the relays found for the words, in the order it came: a pull lists it again.
  @ObservationIgnored var finds: [HomeStorePage] = []
  /// The pulls, and what the last one came to.
  let pulls: ListPulls
  /// The tab shows, and in this run of the sync the profiles of the people followed are asked for already.
  @ObservationIgnored private var isOnScreen = false
  @ObservationIgnored private var asksForFollows = false
  /// What the domain of an address, or the relays, are asked now.
  @ObservationIgnored var question: Task<Void, Never>?

  init(session: AccountSession, in list: SearchedList? = nil, pause: Duration = .milliseconds(200)) {
    (self.session, self.list, self.pause) = (session, list, pause)
    pulls = ListPulls(session.pullHost)
    source = SearchSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    source.opensWarnings = { AppPreferences.shared.opensWarnings }
    session.writer.petnames.follow(source, knowing: list?.person)
  }

  // MARK: The field

  private func typed() {
    let next = list == nil ? SearchTerm(text) : SearchTerm(wordsOf: text)
    guard next != .privateKey else {
      text = ""
      keysTaken += 1
      enter(.empty)
      keyRefused = true
      return
    }
    keyRefused = false
    guard next != term else { return }
    enter(next)
    switch next {
    case .person, .post: openNamed()
    case .empty, .privateKey, .address, .hashtag, .words: break
    }
  }

  /// Another text: whatever ran for the one before ends. Its results stay until the new ones are read, or the screen
  /// would go empty at every letter.
  private func enter(_ next: SearchTerm) {
    question?.cancel()
    (term, asking, lookup, finds) = (next, .notAsked, nil, [])
    read(after: pause)
  }

  /// The search key of the keyboard, and the first row's tap.
  func submit() {
    switch term {
    case .empty, .privateKey: break
    case .person, .post, .hashtag: openNamed()
    case .address(let address, _): lookUp(address)
    case .words: askRelays()
    }
  }

  /// Opens what the text names by itself.
  private func openNamed() {
    switch term {
    case .person(let key): open(.profile(key))
    case .post(let name, let hints): open(.post(name, hints))
    case .hashtag(let hashtag): open(.hashtag(hashtag))
    case .empty, .privateKey, .address, .words: break
    }
  }

  private func lookUp(_ address: NIP05Address) {
    guard lookup != .running else { return }
    lookup = .running
    question = Task {
      do throws(AccountEntry.Failure) {
        let key = try await session.lookUp(address: "\(address)")
        guard !Task.isCancelled else { return }
        lookup = nil
        open(.profile(key))
      } catch {
        if !Task.isCancelled { lookup = .failed(EntryProblem(error).message) }
      }
    }
  }

  // MARK: Run

  /// Serves the screen on the sync running now until the task is cancelled; after a restart it searches again for what
  /// is in the field.
  func run() async {
    question?.cancel()
    (sync, feed, asking, lookup, isReady) = (nil, nil, .notAsked, nil, false)
    finds = []
    (hasNoStore, asksForFollows) = (false, false)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return endReading() }
      inputs = read
    } catch {
      problem = Self.readProblem
      return endReading()
    }
    let rules = session.mutes.rules
    source.setMutes(rules)
    let feed = SearchFeed(store: inputs.store, mutes: rules, scope: list?.scope)
    searchList = try? await feed.searchList(of: session.account)
    personsRelays = (try? await feed.personsRelays()) ?? []
    let first = await HomeTimelineModel.firstState(inputs.sync)
    guard !Task.isCancelled else { return }
    (self.feed, sync, isReady, problem) = (feed, inputs.sync, true, nil)
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    if words != nil { read() }
    let follows = Task { await self.lookUpFollows() }
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let mode = Task { await self.follow(inputs.sync, network: first.resolveNetwork) }
    defer {
      mode.cancel()
      follows.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events where !batch.isEmpty { await take(batch, feed) }
  }

  private func endReading() { (hasNoStore, isReading) = (true, false) }

  private func follow(_ sync: any AccountSync, network: ResolveNetwork) async {
    var before = network
    for await state in await sync.states() where state.resolveNetwork != before {
      before = state.resolveNetwork
      source.setMobileData(before.mobileData, picturesWait: before.picturesWait)
    }
  }

  /// A batch the store inserted: the profiles are known from now on, and what shows takes what is about it. New posts
  /// come with the next search.
  private func take(_ batch: [Event], _ feed: SearchFeed) async {
    await feed.learn(batch)
    if batch.contains(where: { $0.kind == 0 }) { await readPeople(from: feed) }
    if batch.contains(where: { $0.kind == RelayLists.searchListKind && $0.pubkey == session.account }) {
      searchList = (try? await feed.searchList(of: session.account)) ?? searchList
    }
    let concerns = source.concerns(batch)
    guard !concerns.isEmpty, let page = try? await feed.judged(concerns) else { return }
    source.receive(page)
    judgeAgain(after: page)
  }

  // MARK: Mutes

  /// The account's mutes changed: what shows dims where it is, and the next search leaves it out.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    judge()
  }

  /// The rules may have changed while the page was read: what it brought is judged by those now.
  func judgeAgain(after page: HomeStorePage) {
    if source.isOutdated(page) { judge() }
  }

  private func judge() {
    guard let feed else { return }
    let request = source.muteRequest
    Task { if let answer = try? await feed.judge(request) { source.receive(answer) } }
  }

  // MARK: People the account follows

  /// The tab shows.
  func appeared() {
    isOnScreen = true
    Task { await lookUpFollows() }
  }

  func disappeared() { isOnScreen = false }

  /// Finding somebody already known is what the search is used for most, but the store has the profiles of those alone
  /// whose posts were drawn. The others' are asked for once a run, when the tab shows, one piece after another, so the
  /// lookups of the rows on screen wait for one request at most. What comes shows as every batch does.
  private func lookUpFollows() async {
    guard list == nil, isOnScreen, !asksForFollows, let sync, let feed else { return }
    asksForFollows = true
    guard await Self.isLive(sync), let missing = try? await feed.unnamed(among: await sync.homeAuthors() ?? []) else {
      return
    }
    for start in stride(from: 0, to: missing.count, by: Self.followsPiece) {
      // The relays may be gone meanwhile (the app left the foreground): nobody would be asked.
      guard await Self.isLive(sync), self.sync === sync else { return }
      let piece = Array(missing[start...].prefix(Self.followsPiece))
      let result = await sync.lookUpProfiles(piece, for: .follows)
      session.links.profilesAnswered(of: result.answered)
    }
  }

  static let followsPiece = 50

  /// Waits until a relay of the home plan is read. Before that nobody could be asked. `false`: the sync stopped.
  private static func isLive(_ sync: any AccountSync) async -> Bool {
    for await state in await sync.states() where state.relays.values.contains(where: { $0.liveSince != nil }) {
      return true
    }
    return false
  }
}
