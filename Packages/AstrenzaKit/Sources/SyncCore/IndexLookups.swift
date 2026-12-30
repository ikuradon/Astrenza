import AstrenzaCore
import NostrKit
import RelayCore

/// The second question about people (decision 0002, "Resolvers"): whose profile, or whose relay list, the relays asked
/// first did not have is looked for on the index relays, then on bootstrap relays that are open. Pure; the shell submits
/// the requests, feeds back what came, and runs the timers.
///
/// An index relay sees everybody's phones, so this is kept light: at most one question an `interval`, about at most
/// `peoplePerQuestion` people, over a connection that stays while the next question is known. Only an opened profile
/// does not wait for its turn; it takes others along, and the interval starts anew.
public struct IndexLookups: Hashable, Sendable {
  /// Who asks: the order in which people get their turn.
  public enum Place: Int, Hashable, Comparable, Sendable {
    /// Their profile was opened. It does not wait.
    case opened
    /// Their posts are on the screen, or near it.
    case screen
    /// People the account follows, for the search.
    case follows
    case other

    public static func < (lhs: Place, rhs: Place) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  public static let requestPrefix = "index-"
  public static let peoplePerQuestion = 50
  public static let interval: Interval = .minutes(1)
  /// The wait after a question no relay answered, in place of `interval`.
  public static let pause: Interval = .minutes(5)
  /// The time limit of one step of a question.
  public static let deadline: Interval = .seconds(8)
  /// How long a connection stays after a question when no other is known.
  public static let linger: Interval = .seconds(30)
  /// Whom a relay has nothing of is not looked for again so soon.
  public static let notAgainFor: Interval = .hours(24)
  public static let waitingLimit = 500

  struct Want: Hashable, Sendable {
    var kinds: Set<Int>
    var place: Place
    /// The newest call goes first: whoever was on the screen before it is not there any more.
    var turn: Int
    var index: Int

    func isBefore(_ other: Want) -> Bool {
      place != other.place ? place < other.place : (-turn, index) < (-other.turn, other.index)
    }
  }

  struct Question: Hashable, Sendable {
    let people: Set<PublicKey>
    /// What of them is still missing.
    var wants: [PublicKey: Want]
    /// The relays not asked yet, step by step: each step asks for what the ones before it did not bring.
    var steps: [[RelayURL]]
    var running: Set<RequestID> = []
    /// By kind, those of whom an answer said that there is nothing, or brought something that is no use.
    var none: [Int: Set<PublicKey>] = [:]
    var isAnswered = false
  }

  struct Request: Hashable, Sendable {
    let question: Int
    let relay: RelayURL
    let asked: [Int: Set<PublicKey>]
    var received: [Int: Int] = [:]
    var brought: [Int: Set<PublicKey>] = [:]
  }

  /// What a question does next.
  public enum Step: Hashable, Sendable {
    /// Send these, and end the step at the deadline at the latest.
    case ask([IndexRequest])
    /// The question ended. Those it was about.
    case ended(Set<PublicKey>)
  }

  private(set) var waiting: [PublicKey: Want] = [:]
  private var questions: [Int: Question] = [:]
  private var requests: [RequestID: Request] = [:]
  private var askedUntil: [PublicKey: [Int: Instant]] = [:]
  private var nextAt: Instant?
  private var (turns, lastQuestion, lastRequest) = (0, 0, 0)
  /// The index relays whose connection stays for the next question.
  public private(set) var held: Set<RelayURL> = []

  public init() {}

  public static func isLookup(_ id: RequestID) -> Bool { id.raw.hasPrefix(requestPrefix) }

  /// The relays with a request running.
  public var busy: Set<RelayURL> { Set(requests.values.map(\.relay)) }

  public func requests(on relay: RelayURL) -> [RequestID] {
    requests.filter { $0.value.relay == relay }.keys.sorted { $0.raw < $1.raw }
  }

  /// Whether one of them waits or is asked about now.
  public func looksFor(_ people: Set<PublicKey>) -> Bool {
    !people.isDisjoint(with: waiting.keys) || questions.values.contains { !$0.people.isDisjoint(with: people) }
  }

  // MARK: - Who waits

  /// These people's events of `kinds` are wanted. What was looked for within the day, or is asked for now, is not taken.
  public mutating func want(_ people: [PublicKey], kinds: Set<Int>, for place: Place, now: Instant) {
    turns += 1
    for (index, person) in people.enumerated() {
      let running = questions.values.compactMap { $0.wants[person]?.kinds }.reduce(into: Set()) { $0.formUnion($1) }
      let missing = kinds.filter { (askedUntil[person]?[$0]).map { $0 <= now } ?? true }.subtracting(running)
      guard !missing.isEmpty else { continue }
      let before = waiting[person]
      waiting[person] = Want(
        kinds: missing.union(before?.kinds ?? []), place: min(place, before?.place ?? place), turn: turns, index: index)
    }
    guard waiting.count > Self.waitingLimit else { return }
    for person in inOrder.dropFirst(Self.waitingLimit) { waiting[person] = nil }
  }

  public var waitingPeople: [PublicKey] { Array(waiting.keys) }

  private var inOrder: [PublicKey] {
    waiting.sorted { $0.value.isBefore($1.value) }.map(\.key)
  }

  /// What is stored by now, by kind, is wanted no more. Returns who waits no longer.
  public mutating func drop(stored: [Int: Set<PublicKey>]) -> Set<PublicKey> {
    let done = waiting.filter { Self.isStored($0.value.kinds, of: $0.key, stored) }.keys
    for person in done { waiting[person] = nil }
    return Set(done)
  }

  private static func isStored(_ kinds: Set<Int>, of person: PublicKey, _ stored: [Int: Set<PublicKey>]) -> Bool {
    kinds.allSatisfy { stored[$0]?.contains(person) ?? false }
  }

  // MARK: - Questions

  /// When the next question may go out; nil: nobody waits. `onlyOpened`: in Low Data Mode only opened profiles are
  /// asked about, and the others wait on.
  public func next(now: Instant, onlyOpened: Bool) -> Instant? {
    if waiting.values.contains(where: { $0.place == .opened }) { return now }
    guard !onlyOpened, !waiting.isEmpty else { return nil }
    return max(now, nextAt ?? now)
  }

  /// Starts a question about whoever's turn it is, and returns its number.
  public mutating func start(_ steps: [[RelayURL]], onlyOpened: Bool, now: Instant) -> Int {
    askedUntil = askedUntil.compactMapValues { kinds in
      let kinds = kinds.filter { $0.value > now }
      return kinds.isEmpty ? nil : kinds
    }
    let people = inOrder.filter { !onlyOpened || waiting[$0]?.place == .opened }.prefix(Self.peoplePerQuestion)
    var wants: [PublicKey: Want] = [:]
    for person in people { wants[person] = waiting.removeValue(forKey: person) }
    lastQuestion += 1
    questions[lastQuestion] = Question(people: Set(people), wants: wants, steps: steps)
    nextAt = now + Self.interval
    return lastQuestion
  }

  public func isRunning(_ question: Int) -> Bool { questions[question] != nil }
  public func isAsking(_ question: Int) -> Bool { !(questions[question]?.running.isEmpty ?? true) }
  public func people(of question: Int) -> [PublicKey] { questions[question].map { Array($0.people) } ?? [] }

  /// After the start, and after each step ended: the next step for what the store still lacks (`stored`, by kind), or
  /// the end.
  public mutating func step(_ number: Int, stored: [Int: Set<PublicKey>], now: Instant) -> Step {
    guard var question = questions[number] else { return .ended([]) }
    for (person, want) in question.wants {
      let missing = want.kinds.filter { !Self.isStored([$0], of: person, stored) }
      question.wants[person]?.kinds = missing
      if missing.isEmpty { question.wants[person] = nil }
    }
    question.steps.removeAll(where: \.isEmpty)
    guard !question.wants.isEmpty, !question.steps.isEmpty else {
      questions[number] = nil
      return end(question, now: now)
    }
    var asked: [Int: Set<PublicKey>] = [:]
    for (person, want) in question.wants { for kind in want.kinds { asked[kind, default: []].insert(person) } }
    let filters = asked.keys.sorted().compactMap { kind in
      asked[kind].map { Filter(authors: $0.sorted(), kinds: [kind], limit: $0.count) }
    }
    var sent: [IndexRequest] = []
    for relay in question.steps.removeFirst() {
      lastRequest += 1
      let id = RequestID("\(Self.requestPrefix)\(lastRequest)")
      requests[id] = Request(question: number, relay: relay, asked: asked)
      question.running.insert(id)
      if BootstrapRelays.isIndex(relay) { held.insert(relay) }
      sent.append(IndexRequest(relay: relay, spec: RequestSpec(id: id, mode: .fetch, filters: filters)))
    }
    questions[number] = question
    return .ask(sent)
  }

  /// Whom nothing was found of is left alone for a day; whom no answer spoke of waits for another turn.
  private mutating func end(_ question: Question, now: Instant) -> Step {
    for (person, want) in question.wants {
      let none = want.kinds.filter { question.none[$0]?.contains(person) ?? false }
      for kind in none { askedUntil[person, default: [:]][kind] = now + Self.notAgainFor }
      let unsaid = want.kinds.subtracting(none)
      guard !unsaid.isEmpty, waiting[person] == nil else { continue }
      waiting[person] = Want(kinds: unsaid, place: max(want.place, .screen), turn: want.turn, index: want.index)
    }
    if !question.isAnswered, !question.wants.isEmpty { nextAt = now + Self.pause }
    return .ended(question.people)
  }

  // MARK: - Answers

  public mutating func received(_ events: [Event], for id: RequestID) {
    for event in events where requests[id]?.asked[event.kind]?.contains(event.pubkey) ?? false {
      requests[id]?.received[event.kind, default: 0] += 1
      requests[id]?.brought[event.kind, default: []].insert(event.pubkey)
    }
  }

  /// A request ended, `isAnswered` with an EOSE; the question whose step ended with it. Only an answer that is shorter
  /// than it could have been speaks of those it does not name: one index relay fills its answer with old versions of a
  /// few people, and then says that this is all. `maxLimit`: the most events the relay sends.
  public mutating func finished(_ id: RequestID, isAnswered: Bool, maxLimit: Int? = nil) -> Int? {
    guard let request = requests.removeValue(forKey: id) else { return nil }
    questions[request.question]?.running.remove(id)
    if isAnswered {
      questions[request.question]?.isAnswered = true
      for (kind, people) in request.asked {
        let brought = request.brought[kind] ?? []
        let isWhole = request.received[kind] ?? 0 < min(people.count, maxLimit ?? .max)
        questions[request.question]?.none[kind, default: []].formUnion(isWhole ? people : brought)
      }
    }
    return isAsking(request.question) ? nil : request.question
  }

  /// The step reached its deadline: the requests to cancel. The question goes on with `step`.
  public mutating func expire(_ question: Int) -> [(relay: RelayURL, id: RequestID)] {
    let running = questions[question]?.running.sorted { $0.raw < $1.raw } ?? []
    questions[question]?.running = []
    return running.compactMap { id in requests.removeValue(forKey: id).map { ($0.relay, id) } }
  }

  /// No question is near: the index relays' connections may close.
  public mutating func letGo() { held = [] }

  /// Its connection is gone.
  public mutating func letGo(_ relay: RelayURL) { held.remove(relay) }
}

/// One request of a step.
public struct IndexRequest: Hashable, Sendable {
  public let relay: RelayURL
  public let spec: RequestSpec
}
