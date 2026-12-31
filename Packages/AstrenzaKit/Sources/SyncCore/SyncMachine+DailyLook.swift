import AstrenzaCore
import NostrKit
import RelayCore

// When the daily look runs and whom it asks (`DailyLook`).
extension SyncMachine {
  /// The daily look asks its relays now.
  public var isLooking: Bool { look.phase == .asks }

  /// After every input. It stops as soon as the network costs something or the app is left, and gives way to a question
  /// of the user's.
  mutating func stepLook(_ output: inout [SyncCommand]) {
    guard config.looks, account != nil else { return }
    guard config.mode == .outbox, backfillMayPage, !reach.savesData else { return stopLook(&output) }
    switch look.phase {
    case .waits: beginLook(&output)
    case .begins: break
    case .asks: askOn(&output)
    }
  }

  mutating func lookAnswer(_ answer: DailyLook.Answer) {
    guard look.phase == .begins else { return }
    switch answer {
    case .notNow: (look.phase, look.notBefore) = (.waits, now + DailyLook.putOff)
    case .quiet(let people):
      if !look.kept.goesOn(at: unixNow) { (look.kept.began, look.kept.asked) = (unixNow, []) }
      (look.phase, look.quiet) = (.asks, people)
      let new = config.budget.isLimited ? [] : bootstrapToLookAt()
      (look.relays, look.new) = (openToLookAt() + new, Set(new))
    }
  }

  private mutating func beginLook(_ output: inout [SyncCommand]) {
    guard look.kept.isDue(at: unixNow) else { return }
    let opens = max(reach.heldSince + DailyLook.openFor, look.notBefore)
    guard now >= opens else {
      guard look.wakes != opens else { return }
      look.wakes = opens
      return output.append(.scheduleTimer(.look, at: opens))
    }
    // What the return itself brings comes first.
    guard !isResuming, reach.late.isEmpty, !isBackfilling, statuses.values.contains(where: { $0.link == .open }) else {
      return
    }
    look.phase = .begins
    let people = Set(plan.follows).union(plan.relaysByAuthor.keys).sorted()
    output.append(.look(people: people, since: unixNow - DailyLook.quietReach))
  }

  // MARK: - Whom

  /// Every open relay somebody writes to or is read from, the one for most people first.
  private func openToLookAt() -> [RelayURL] {
    let open = statuses.keys.filter { isOpen($0) && isLeftToLookAt($0) }
    let people = Dictionary(uniqueKeysWithValues: open.map { ($0, peopleToAskFor($0).count) })
    return open.sorted { people[$0] != people[$1] ? people[$0, default: 0] > people[$1, default: 0] : $0 < $1 }
  }

  /// Some of the bootstrap relays that are not open, other ones each day. Not with a limit of the user's, which is one
  /// for the look too.
  private func bootstrapToLookAt() -> [RelayURL] {
    let others = reach.fallback.filter { !isOpen($0) }
    let first = others.isEmpty ? 0 : Int(unixNow / 86_400) % others.count
    let turned = (others[first...] + others[..<first]).filter { isLeftToLookAt($0) && !gone.contains($0) }
    return Array(turned.prefix(DailyLook.newRelays))
  }

  private func isOpen(_ relay: RelayURL) -> Bool { statuses[relay]?.link == .open }

  private func isLeftToLookAt(_ relay: RelayURL) -> Bool {
    !look.kept.asked.contains(relay) && cannotServe[relay] == nil && refusing[relay] == nil
      && !BootstrapRelays.isIndex(relay) && !peopleToAskFor(relay).isEmpty
  }

  /// The people who name the relay, and those it is read for. A bootstrap relay may have whoever was quiet.
  private func peopleToAskFor(_ relay: RelayURL) -> Set<PublicKey> {
    let named = routes.values.filter { $0.relays.contains(relay) }.map(\.author)
    return Set(named).union(relays[relay]?.authors ?? []).union(reach.fallback.contains(relay) ? look.quiet : [])
  }

  private func lookQuestions(_ relay: RelayURL) -> [DailyLook.Question] {
    let people = peopleToAskFor(relay)
    let quiet = people.intersection(look.quiet)
    return [(people.subtracting(quiet), DailyLook.reach), (quiet, DailyLook.quietReach)].filter { !$0.0.isEmpty }
      .map { DailyLook.Question(authors: $0.sorted(), since: unixNow - $1) }
  }

  // MARK: - Asking

  private mutating func askOn(_ output: inout [SyncCommand]) {
    let asked = queries.ranges.values.filter { $0.query.raw > 0 }
    guard asked.isEmpty, !isFillingGap, !isLoadingOlder else { return giveWay(on: Set(asked.map(\.relay)), &output) }
    while look.running.count < DailyLook.relaysAtOnce {
      if look.idleRelay == nil, !look.relays.isEmpty {
        let next = look.relays.removeFirst()
        // One that closed meanwhile is not opened for this.
        if isOpen(next) || look.new.contains(next) { look.questions[next] = lookQuestions(next) }
        continue
      }
      guard let relay = look.idleRelay, let question = look.questions[relay]?.first else { break }
      var spec = QuerySpec(
        authors: question.authors, kinds: config.kinds, until: question.until, since: question.since,
        pages: question.pages, recordsCoverage: false)
      (spec.relays, spec.pageSize, spec.asksAgain) = ([relay], DailyLook.pageSize, true)
      let id = look.nextID()
      look.running[id] = relay
      queryInput(.start(id, spec, lists: [], coverage: ShapeCoverage()), &output)
    }
    guard look.running.isEmpty, look.questions.isEmpty, look.relays.isEmpty else { return }
    look.stop()
    look.kept = DailyLook.Kept(ended: unixNow)
    output.append(.report(.looked(look.kept, isDone: true)))
  }

  // MARK: - Comparing

  // Nearly all of a day is known, so a relay that offers NIP-77 is asked what is missing here instead of for
  // everything. Whatever goes wrong with it, the question of every other relay follows: a relay that cannot do it, breaks
  // off, talks nonsense or takes too long costs that much and hides nothing.

  func compares(_ plan: QueryRangePlan) -> Bool {
    look.running[plan.query] != nil && !look.plain.contains(plan.relay) && !plan.isRest
      && statuses[plan.relay]?.limits.compares == true
  }

  /// The request a query's pager wants, for a look one that leaves out what is known.
  func pageRequest(_ id: RequestID, of range: QueryRange, _ filter: Filter) -> RequestSpec {
    var filter = filter
    if range.compares { filter.limit = nil }
    return RequestSpec(id: id, mode: .fetch, operation: range.compares ? .compare : .req, filters: [filter])
  }

  /// A comparison ended: when it went through, its piece of the question is done, but for what it left open. That is
  /// asked with a REQ once every piece is through.
  mutating func compared(_ id: Int, piece: Int, _ outcome: RequestOutcome, _ output: inout [SyncCommand]) {
    guard case .compared(_, let rest)? = outcome.ends.first, var range = queries.ranges[id] else {
      return askPlainly(id, &output)
    }
    range.rest = [range.rest, rest].compactMap(\.self).max()
    let commands = range.pager.skip(piece)
    queries.ranges[id] = range
    guard range.pager.status == .done, let rest = range.rest, rest > range.since else {
      return carryOut(commands, of: id, &output)
    }
    var plan = range.plan
    (plan.until, plan.isRest) = (min(rest, plan.until), true)
    ask(plan, insteadOf: range, &output)
  }

  mutating func askPlainly(_ id: Int, _ output: inout [SyncCommand]) {
    guard let range = queries.ranges[id] else { return }
    look.plain.insert(range.relay)
    ask(range.plan, insteadOf: range, &output)
  }

  private mutating func ask(_ plan: QueryRangePlan, insteadOf range: QueryRange, _ output: inout [SyncCommand]) {
    queries.ranges[range.id] = nil
    output.append(.cancelTimer(.query(range.id)))
    cancelRequests(of: range, &output)
    startQueryRange(plan, restarts: range.restarts, &output)
  }

  /// The user's question goes first: where the look asks the same relay it stops, and goes on from there afterwards.
  private mutating func giveWay(on relays: Set<RelayURL>, _ output: inout [SyncCommand]) {
    for id in look.running.filter({ relays.contains($0.value) }).keys.sorted() {
      look.givenWay.insert(id)
      for range in queries.ranges(of: id) { endQueryRange(range, .stopped(.timeLimit), &output) }
    }
  }

  private mutating func stopLook(_ output: inout [SyncCommand]) {
    // The timer of a wait that was cut says nothing.
    look.wakes = nil
    guard look.phase != .waits else { return }
    let began = look.phase == .asks
    for id in look.running.keys.sorted() { queryInput(.cancel(id), &output) }
    look.stop()
    if began { output.append(.report(.looked(look.kept, isDone: false))) }
  }
}
