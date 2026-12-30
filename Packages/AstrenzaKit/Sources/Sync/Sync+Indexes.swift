import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import StoreCore
import SyncCore

/// The second question about people, in the shell's input queue.
enum IndexWork: Sendable {
  /// Somebody waits, or what held the next question back is over.
  case look
  /// A request ended outside the pool's output (its session closed under it): not answered.
  case unanswered(RequestID)
}

enum IndexTimer: Hashable, Sendable {
  /// The next question may go out.
  case question
  /// The time limit of a step of one.
  case step(Int)
  /// No question went out for a while.
  case idle
}

/// The second question about people, and what the shell keeps for it.
struct IndexQuestions {
  var lookups = IndexLookups()
  /// The path is in Low Data Mode.
  var pathIsConstrained = false
  /// The calls that wait for the question about people whose profile was opened, by number, with those still missing.
  var calls: [Int: (people: Set<PublicKey>, resume: CheckedContinuation<Void, Never>)] = [:]
  var lastCall = 0
  /// The notes to ask for again when their author's relay list comes.
  var notes = NotesAgain()
}

// Whose profile or relay list the relays asked first did not have is looked for on the index relays (decision 0002,
// "Resolvers"): `IndexLookups` says when, whom and where; the shell submits on sessions as queries open them, and reads
// from the store what came.
extension Sync {
  /// Lets people wait for their turn. Not with "My relays only", which asks neither an index nor a bootstrap relay.
  func wantFromIndexes(_ people: [PublicKey], kinds: Set<Int>, for place: IndexLookups.Place) {
    guard !stopped, !people.isEmpty, readRule.mode == .outbox else { return }
    indexes.lookups.want(people, kinds: kinds, for: place, now: now)
    inbox.append(.indexes(.look))
    track { [weak self] in await self?.pump() }
  }

  /// Returns once these people were asked about; at once when they are not to be asked about now.
  func waitForIndexes(_ people: [PublicKey]) async {
    guard !stopped, foreground, pathAvailable, indexes.lookups.looksFor(Set(people)) else { return }
    indexes.lastCall += 1
    let number = indexes.lastCall
    await withCheckedContinuation { indexes.calls[number] = (Set(people), $0) }
  }

  func perform(_ work: IndexWork) async {
    switch work {
    case .look: await lookOnIndexes()
    case .unanswered(let id): await indexRequestFinished(id, isAnswered: false)
    }
  }

  func fired(_ timer: IndexTimer) async {
    switch timer {
    case .question: await lookOnIndexes()
    case .step(let question): await indexStepExpired(question)
    case .idle: await indexesIdle()
    }
  }

  /// After an input of the sync machine: what may go out again now.
  func indexesFollow(_ input: SyncInput) async {
    switch input {
    case .foreground, .networkPath(available: true): await lookOnIndexes()
    case .background, .networkPath(available: false): timers.cancel(.indexes(.question))
    default: break
    }
  }

  /// Sends the next question when its time has come, else waits for that. Nothing goes out in the background or
  /// without a path; in Low Data Mode only for an opened profile.
  private func lookOnIndexes() async {
    timers.cancel(.indexes(.question))
    guard !stopped else { return }
    guard foreground, pathAvailable, readRule.mode == .outbox else {
      return endIndexCalls(waitingFor: Set(indexes.lookups.waitingPeople))
    }
    let stored = indexes.lookups.drop(stored: storedForIndexes(indexes.lookups.waitingPeople))
    endIndexCalls(waitingFor: stored)
    askForNotesAgain(by: stored)
    let onlyOpened = indexes.pathIsConstrained
    guard let at = indexes.lookups.next(now: now, onlyOpened: onlyOpened) else { return }
    guard at <= now else { return timers.schedule(.indexes(.question), at: at) }
    await advanceIndexes(indexes.lookups.start(indexSteps, onlyOpened: onlyOpened, now: now))
  }

  /// The index relay that answers in full first, the other one for those it did not bring, then two bootstrap relays that
  /// are open anyway.
  private var indexSteps: [[RelayURL]] {
    let indexes = BootstrapRelays.indexes.reversed().compactMap {
      BootstrapRelays.spelling(of: $0, in: settings.bootstrap)
    }
    let others = settings.bootstrap.filter { relay in
      !BootstrapRelays.isIndex(relay) && sessions[relay] != nil && machine?.cannotServe[relay] == nil
    }
    return indexes.map { [$0] } + [Array(others.prefix(2))]
  }

  /// Their connection outlasts the wait for the next question; the shell closes it.
  static func indexConnections(_ settings: SyncSettings, like usual: ConnectionConfig) -> [RelayURL: ConnectionConfig] {
    var patient = usual
    patient.idleGrace = IndexLookups.interval + .seconds(30)
    let indexes = Set(settings.bootstrap.filter(BootstrapRelays.isIndex))
    return Dictionary(uniqueKeysWithValues: indexes.map { ($0, patient) })
  }

  /// Starts the question's next step once none of it runs, or ends it.
  private func advanceIndexes(_ question: Int) async {
    while !stopped, indexes.lookups.isRunning(question), !indexes.lookups.isAsking(question) {
      timers.cancel(.indexes(.step(question)))
      let stored = storedForIndexes(indexes.lookups.people(of: question))
      switch indexes.lookups.step(question, stored: stored, now: now) {
      case .ask(let requests):
        timers.schedule(.indexes(.step(question)), at: now + IndexLookups.deadline)
        for request in requests { await submitIndex(request) }
      case .ended(let people):
        endIndexCalls(waitingFor: people)
        askForNotesAgain(by: people)
        timers.schedule(.indexes(.idle), at: now + IndexLookups.linger)
        inbox.append(.indexes(.look))
      }
    }
    if !stopped { await releaseQuerySessions() }
  }

  private func submitIndex(_ request: IndexRequest) async {
    var submitted = false
    if !stopped, await ensureSessionWithinCap(request.relay, for: .request(request.spec.filters)) {
      submitted = await pool.submit(request.spec, to: key(request.relay))
    }
    if !submitted { _ = indexes.lookups.finished(request.spec.id, isAnswered: false) }
  }

  func indexRequestFinished(_ id: RequestID, isAnswered: Bool, on relay: RelayURL? = nil) async {
    var limit: Int?
    if let relay { limit = await pool.limits(key(relay))?.maxLimit }
    guard let question = indexes.lookups.finished(id, isAnswered: isAnswered, maxLimit: limit) else { return }
    await advanceIndexes(question)
  }

  /// A step reached its deadline: its requests still running are cancelled, and the next one starts.
  private func indexStepExpired(_ question: Int) async {
    for (relay, id) in indexes.lookups.expire(question) { await pool.cancel(id, on: key(relay)) }
    await advanceIndexes(question)
  }

  /// Some time after a question: the index relays' connections close, unless the next one is known and near.
  private func indexesIdle() async {
    let next =
      indexes.pathIsConstrained || !foreground || !pathAvailable
      ? nil : indexes.lookups.next(now: now, onlyOpened: false)
    if let next, next - now <= IndexLookups.interval { return }
    indexes.lookups.letGo()
    await releaseQuerySessions()
  }

  /// The session closed under the question's requests: the pool ends nothing it held.
  func indexSessionClosed(_ relay: RelayURL) {
    indexes.lookups.letGo(relay)
    for id in indexes.lookups.requests(on: relay) { inbox.append(.indexes(.unanswered(id))) }
  }

  /// A connection kept for the next question alone gives its place to whoever needs one.
  func giveIndexSocket(to relay: RelayURL) async {
    guard sessions[relay] == nil, sessions.count >= socketCap else { return }
    let idle = indexes.lookups.held.subtracting(indexes.lookups.busy).filter { held in
      sessions[held] == .discovery && !usedBesideIndexes.contains(held) && !busyDiscoverySessions.contains(held)
    }
    guard let victim = idle.min() else { return }
    await closeSession(victim)
  }

  private func endIndexCalls(waitingFor people: Set<PublicKey>) {
    for number in indexes.calls.keys.sorted() {
      indexes.calls[number]?.people.subtract(people)
      guard indexes.calls[number]?.people.isEmpty == true else { continue }
      indexes.calls.removeValue(forKey: number)?.resume.resume()
    }
  }

  func wakeIndexCalls() {
    let calls = indexes.calls
    indexes = IndexQuestions()
    for call in calls.values { call.resume.resume() }
  }

  /// Who of them has a profile, and who a relay list.
  private func storedForIndexes(_ people: [PublicKey]) -> [Int: Set<PublicKey>] {
    guard !people.isEmpty else { return [:] }
    let lists = Set(storedLists(of: people, legacy: false).map(\.pubkey))
    return [0: storedProfiles(of: people), RelayLists.relayListKind: lists]
  }
}
