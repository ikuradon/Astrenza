import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import SyncCore
import TimelineSources

/// How a post's conversation comes from the relays: `ConversationWalk` says what to ask and when it is done, this asks.
extension PostDetailModel {
  /// How long the relay lists of people whose replies were found are waited for, before the replies to them are asked
  /// for without.
  static let relayListPatience = Duration.seconds(2)
  /// Replies are asked for from this long before the last time on: a clock may be wrong, and a relay late.
  static let newsSlack: Int64 = 600

  /// Whether it led to something to ask.
  @discardableResult
  func handle(_ input: ConversationWalk.Input) -> Bool {
    guard let sync, var walk else { return false }
    let commands = walk.handle(input, now: Self.now)
    self.walk = walk
    if rows.status != walk.status { rows.status = walk.status }
    if walk.status != .looking { rows.pulls?.first.end() }
    let leftOut = Set(walk.leftOut)
    if !leftOut.isEmpty { source.lookupEnded(NoteLookupResult(failed: Set(leftOut.map(PostName.id)))) }
    for command in commands { start(asks: true) { await self.carryOut(command, on: sync) } }
    wake?.cancel()
    wake = walk.wake.map { wake in
      Task {
        try? await Task.sleep(for: .milliseconds(max(0, wake.milliseconds - Self.now.milliseconds)))
        if !Task.isCancelled { handle(.tick) }
      }
    }
    questionEnded()
    return !commands.isEmpty
  }

  private static var now: Instant { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) }
  private static var second: Int64 { Int64(Date.now.timeIntervalSince1970) }

  private func carryOut(_ command: ConversationWalk.Command, on sync: any AccountSync) async {
    switch command {
    case .ask(let question):
      let asked = Self.second
      let end = await ended(await completed(question, on: sync), on: sync)
      guard isCurrent(sync) else { return }
      if question.isTop || (question.isNews && end == .complete) { knownUntil = max(knownUntil, asked) }
      lastAsked = max(lastAsked, knownUntil)
      start { await self.countReplies(to: question, end, sync) }
      await reload()
      handle(.ended(question, end))
    case .lookUp(let lookup): await lookUp(lookup, on: sync)
    case .learn(let people):
      var known = await readable(people)
      let unknown = people.filter { !known.contains($0) }
      if !unknown.isEmpty {
        _ = await ended(Self.relayListsSpec(of: unknown), on: sync)
        known = await readable(people)
      }
      if isCurrent(sync) { handle(.learned(readable: known)) }
    }
  }

  // MARK: By hand and by the clock

  /// The row under the replies was tapped.
  func askAgain() {
    switch walk?.status {
    case .more:
      handle(.more)
      start { await self.reload() }
    case .unanswered: begin()
    case .looking, .complete, nil: break
    }
  }

  /// Asks for the newest replies and reactions, while the screen is open. A query ends once it is answered, so it is asked
  /// again and again; nothing in the query layer stays open for one screen. In Low Power Mode a pull does it.
  func askForNews() {
    let now = Self.second
    guard !isMobileData, !lowPower.isOn, !isPaused else { return }
    guard knownUntil > 0, .seconds(now - lastAsked) >= newsInterval else { return }
    guard handle(.news(since: knownUntil - Self.newsSlack)) else { return }
    lastAsked = now
    guard let sync, reactionsKnownUntil > 0 else { return }
    let since = reactionsKnownUntil - Self.newsSlack
    start(asks: true) { await self.askForReactions(on: sync, since: since) }
  }

  // MARK: Relays

  /// The question with the relays that only this device knows of: where the opened post was seen, and those its tags or
  /// the link to it name; and, of a page of replies, where their authors read.
  private func completed(_ question: ConversationWalk.Question, on sync: any AccountSync) async -> QuerySpec {
    var spec = question.spec
    guard !isMobileData else { return spec }
    if question.isTop { spec.hints = await places(of: (spec.tags["e"] ?? []).compactMap(EventID.init(hex:))) }
    let unknown = spec.others.filter { learned.insert($0).inserted }
    guard !unknown.isEmpty else { return spec }
    let known = await readable(unknown)
    let lists = Self.relayListsSpec(of: unknown.filter { !known.contains($0) })
    guard !lists.authors.isEmpty else { return spec }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { _ = await self.ended(lists, on: sync) }
      group.addTask { try? await Task.sleep(for: Self.relayListPatience) }
      await group.next()
      group.cancelAll()
    }
    return spec
  }

  /// Where these posts of the conversation were seen, and what the opened one's tags or the link to it name, unless
  /// those are not to be asked; on mobile data only the usual relays are.
  func places(of posts: [EventID]) async -> [RelayURL] {
    guard !isMobileData else { return [] }
    let seen = (try? await feed?.relays(seen: posts)) ?? []
    guard session.settings.asksNamedRelays else { return seen }
    return seen + ((hints?.explicit ?? []) + source.namedRelays).map { RelayURL($0) }
  }

  private static func relayListsSpec(of people: [PublicKey]) -> QuerySpec {
    QuerySpec(authors: people, kinds: [RelayLists.relayListKind], pages: 1, recordsCoverage: false)
  }

  /// Those of `people` of whom the store knows where they read.
  private func readable(_ people: [PublicKey]) async -> Set<PublicKey> {
    let lists = (try? await feed?.relayLists(of: people)) ?? []
    return Set(people.filter { !QueryPlanner.readRelays(of: $0, lists: lists).isEmpty })
  }

  private func lookUp(_ lookup: ConversationWalk.Lookup, on sync: any AccountSync) async {
    let ids = lookup.ids
    source.lookupBegan(ids)
    // As a tap, which mobile data mode allows the full plan: the user opened this conversation.
    var known: [PostName: NoteHints] = [:]
    for id in ids { known[source.name(of: id)] = source.thread?.wanted[id] }
    let names = ids.map(source.name)
    if let hints, let linked = names.first(where: { $0 == named || $0.address != nil }) { known[linked] = hints }
    let result = await sync.lookUpNotes(names, hints: known, tapped: true)
    guard isCurrent(sync) else { return }
    if !result.found.isEmpty || !result.notFound.isEmpty { pull?.hear(.answered) }
    await reload()
    // A pull that began meanwhile looks for the same posts again: they are not given up yet.
    guard isCurrent(sync) else { return }
    source.lookupEnded(result)
    handle(.lookedUp(lookup))
  }

  /// The page of an article shows the newest version, and that its author took it back: what this device has may be
  /// older than what the relays do.
  func askForNewest(_ article: EventCoordinate, on sync: any AccountSync) async {
    let places = await places(of: [source.thread?.opened.id].compactMap(\.self))
    for (kind, tags) in [(article.kind, ["d": [article.identifier]]), (5, ["a": [article.description]])] {
      var spec = QuerySpec(authors: [article.pubkey], kinds: [kind], tags: tags, pages: 1, recordsCoverage: false)
      spec.hints = places
      _ = await ended(spec, on: sync)
      guard isCurrent(sync) else { return }
    }
  }

  /// Runs `spec` and returns how it ended; `nil` when the task was cancelled or the sync stopped first. What it brings
  /// reaches the screen as the store's batches. A pull hears who answered, but not for a relay list: other relays have
  /// that one.
  func ended(_ spec: QuerySpec, on sync: any AccountSync) async -> QueryEnd? {
    let answersPull = spec.kinds != [RelayLists.relayListKind]
    for await update in await sync.query(spec, readsLocal: false) {
      guard isCurrent(sync) else { return nil }
      switch update {
      case .answered(let answers) where answersPull:
        // What it brings may have replies of its own, which are asked for next.
        let answers = answers.goingOn
        pull?.hear(answers)
        rows.pulls?.first.hear(answers)
      case .ended(let end):
        if end == .complete, answersPull { pull?.hear(.answered) }
        return end
      case .answered, .local, .stored, .found: break
      }
    }
    return nil
  }

  /// Some relay asked said nothing; `nil`: the query never ended.
  static func isUnanswered(_ end: QueryEnd?) -> Bool {
    guard case .partial(let reasons) = end else { return end == nil }
    return reasons.contains { if case .cut = $0 { false } else { $0 != .mobileData } }
  }
}
