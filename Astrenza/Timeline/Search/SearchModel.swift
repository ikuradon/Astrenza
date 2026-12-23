import Foundation
import HomeTimeline
import NostrKit
import Observation
import RelayCore
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// The Search tab (docs/spec.md, "Search and hashtags"). What is typed is looked for on this device alone: people, then
/// posts. Relays get the words when the reader asks for it, and a private key goes nowhere: it is taken out of the field
/// as soon as it can be told. `run()` lives with the tabs, so the results stay while another tab shows.
@MainActor @Observable
final class SearchModel {
  /// What a text or a row opens on the tab's own stack.
  enum Target: Hashable {
    case profile(PublicKey)
    case post(EventID, NoteHints)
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
  /// Private keys taken out of the field so far. Each one ends the field it was typed in: the same one shown again would
  /// still have the key in it.
  private(set) var keysTaken = 0
  let source: SearchSource
  /// The account's sync runs, so relays can be asked.
  private(set) var isReady = false
  /// This device's store is read for the words.
  private(set) var isReading = false
  /// More people than the first few.
  var showsEveryone = false
  var asking = Asking.notAsked
  private(set) var lookup: Lookup?
  /// Set when the store could not be read.
  private(set) var problem: String?
  /// The relay being entered, and why the last one was not taken.
  var newRelay = "" { didSet { if newRelay != oldValue { relayRefusal = nil } } }
  var relayRefusal: String?
  /// Pushes a screen on the tab's stack (`AccountTabsModel`).
  @ObservationIgnored var open: (Target) -> Void = { _ in }
  /// The stored posts go on below this one.
  private var below: TimelineCursor?
  /// The account's search list (kind 10007).
  private(set) var searchList: Event?
  @ObservationIgnored let session: AccountSession
  /// How long the typing rests before the store is read.
  @ObservationIgnored private let pause: Duration
  @ObservationIgnored private(set) var feed: SearchFeed?
  @ObservationIgnored private(set) var sync: (any AccountSync)?
  @ObservationIgnored private(set) var reading: Task<Void, Never>?
  /// What the domain of an address, or the relays, are asked now.
  @ObservationIgnored var question: Task<Void, Never>?

  init(session: AccountSession, pause: Duration = .milliseconds(200)) {
    self.session = session
    self.pause = pause
    source = SearchSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
  }

  // MARK: The field

  private func typed() {
    let next = SearchTerm(text)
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
    (term, asking, lookup) = (next, .notAsked, nil)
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
    case .post(let id, let hints): open(.post(id, hints))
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

  // MARK: This device

  /// The words looked for on this device: an address may be one of a stored profile.
  private var words: SearchWords? {
    switch term {
    case .words(let words), .address(_, let words): words
    case .empty, .privateKey, .person, .post, .hashtag: nil
    }
  }

  private func read(after pause: Duration? = nil) {
    reading?.cancel()
    guard let words else {
      startOver()
      isReading = false
      return
    }
    isReading = true
    reading = Task {
      if let pause { try? await Task.sleep(for: pause) }
      // Without a feed the run has not begun: it reads.
      guard !Task.isCancelled, let feed else { return }
      await read(words, from: feed)
    }
  }

  private func startOver() {
    source.clear()
    (below, showsEveryone) = (nil, false)
  }

  private func read(_ words: SearchWords, from feed: SearchFeed) async {
    do {
      var follows = Set(await sync?.homeAuthors() ?? [])
      follows.remove(session.account)
      let people = try await feed.people(words, follows: follows)
      guard !Task.isCancelled else { return }
      startOver()
      source.show(people: people)
      if case .words = term { try await readPosts(words, from: feed) }
      problem = nil
    } catch {
      guard !Task.isCancelled else { return }
      problem = Self.readProblem
    }
    if !Task.isCancelled { isReading = false }
  }

  private func readPosts(_ words: SearchWords, from feed: SearchFeed) async throws {
    let posts = try await feed.posts(words, below: below)
    guard !Task.isCancelled else { return }
    source.append(stored: posts.page)
    below = posts.next
  }

  /// More stored posts have the words than show.
  var hasMore: Bool { below != nil }

  func showMore() {
    guard let words, let feed, hasMore, !isReading else { return }
    isReading = true
    reading = Task {
      do { try await readPosts(words, from: feed) } catch { if !Task.isCancelled { problem = Self.readProblem } }
      if !Task.isCancelled { isReading = false }
    }
  }

  private static let readProblem = String(localized: "This device's store could not be searched.")

  // MARK: Run

  /// Serves the screen on the sync running now until the task is cancelled; after a restart it searches again for what
  /// is in the field.
  func run() async {
    question?.cancel()
    (sync, feed, asking, lookup, isReady) = (nil, nil, .notAsked, nil, false)
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let rules = session.mutes.rules
    source.setMutes(rules)
    let feed = SearchFeed(store: inputs.store, mutes: rules)
    searchList = try? await feed.searchList(of: session.account)
    let first = await HomeTimelineModel.firstState(inputs.sync)
    guard !Task.isCancelled else { return }
    (self.feed, sync, isReady) = (feed, inputs.sync, true)
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    if words != nil { read() }
    let resolvers = source.connect(inputs.resolvers, mobileData: first.mobileData)
    let mode = Task { await self.follow(inputs.sync, mobileData: first.mobileData) }
    defer {
      mode.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events where !batch.isEmpty { await take(batch, feed) }
  }

  private func follow(_ sync: any AccountSync, mobileData: Bool) async {
    var before = mobileData
    for await state in await sync.states() where state.mobileData != before {
      before = state.mobileData
      source.setMobileData(before)
    }
  }

  /// A batch the store inserted: the profiles are known from now on, and what shows takes what is about it. New posts
  /// come with the next search.
  private func take(_ batch: [Event], _ feed: SearchFeed) async {
    await feed.learn(batch)
    if batch.contains(where: { $0.kind == RelayLists.searchListKind && $0.pubkey == session.account }) {
      searchList = (try? await feed.searchList(of: session.account)) ?? searchList
    }
    let concerns = source.concerns(batch)
    guard !concerns.isEmpty, let page = try? await feed.judged(concerns) else { return }
    source.receive(page)
  }

  /// The account's mutes changed: what shows dims where it is, and the next search leaves it out.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    guard let feed else { return }
    let request = source.muteRequest
    Task { if let answer = try? await feed.judge(request) { source.receive(answer) } }
  }
}
