import AstrenzaCore
import NostrKit
import RelayCore

/// The daily look (docs/spec.md, "Relays and data"; decision 0002, "The daily look"): once a day the relays that are
/// open anyway are asked for the last day of everybody who names them. A relay that answered has a time covered, but that
/// does not say that somebody writes there, nor that a post reached it in time. The look finds both. It claims nothing:
/// its questions record no coverage.
///
/// What it asks and how far it came; the machine says when (`SyncMachine.stepLook`).
public struct DailyLook: Hashable, Sendable {
  /// After the last one ended, in Unix seconds: short enough for somebody who opens the app every evening.
  public static let pause: Int64 = 20 * 3600
  /// How far back it asks, and for somebody of whom nothing came for that long.
  static let reach: Int64 = 86_400
  static let quietReach: Int64 = 3 * 86_400
  /// How long the app has to be open before it.
  static let openFor = Interval.seconds(60)
  /// How long it waits when the shell puts it off.
  static let putOff = Interval.minutes(15)
  static let relaysAtOnce = 2
  /// Bootstrap relays it connects to that nobody reads now.
  static let newRelays = 2
  static let pageSize = 500
  static let pages = 10
  /// What the ids of its requests hold.
  static let requestKind = "query-look"
  /// What tells that somebody wrote, and where.
  public static let postKinds = [1, 6]

  /// The request is one of a look's (of the machine of Home: no other one looks).
  public static func isRequest(_ id: RequestID) -> Bool { id.raw.hasPrefix("sync-\(requestKind)-") }

  /// What is kept with the account.
  public struct Kept: Hashable, Sendable {
    /// When the one that is not done yet began, and which relays it asked.
    public var began: Int64?
    public var asked: Set<RelayURL> = []
    /// When the last one was done.
    public var ended: Int64?

    public init(began: Int64? = nil, asked: Set<RelayURL> = [], ended: Int64? = nil) {
      (self.began, self.asked, self.ended) = (began, asked, ended)
    }

    /// One that was cut goes on for a day; after that the relays it asked have newer posts.
    func goesOn(at unixTime: Int64) -> Bool { began.map { ($0..<$0 + DailyLook.pause).contains(unixTime) } ?? false }

    /// A clock set back lets nobody wait for longer.
    func isDue(at unixTime: Int64) -> Bool {
      goesOn(at: unixTime) || !(ended.map { ($0..<$0 + DailyLook.pause).contains(unixTime) } ?? false)
    }
  }

  /// What the shell says when a look is about to begin (`SyncCommand.look`).
  public enum Answer: Hashable, Sendable {
    /// These wrote nothing that arrived here in the last days.
    case quiet(Set<PublicKey>)
    /// Not now: the phone saves power.
    case notNow
  }

  /// One question to one relay, asked page by page from the newest down.
  struct Question: Hashable, Sendable {
    let authors: [PublicKey]
    let since: Int64
    var until: Int64?
    var pages = DailyLook.pages
  }

  enum Phase: Hashable, Sendable {
    case waits
    /// The shell looks who was quiet.
    case begins
    case asks
  }

  var kept = Kept()
  var phase = Phase.waits
  /// Before that it does not begin: the shell put it off.
  var notBefore = Instant.zero
  /// When the machine looks again whether it may begin.
  var wakes: Instant?
  var quiet: Set<PublicKey> = []
  /// Relays to ask, in order, and those among them it connects to.
  var relays: [RelayURL] = []
  var new: Set<RelayURL> = []
  /// Those it asks now, each with the questions left: the first one runs.
  var questions: [RelayURL: [Question]] = [:]
  var running: [QueryID: RelayURL] = [:]
  /// Questions cut because the user asked something: they go on where they were.
  var givenWay: Set<QueryID> = []
  /// Relays that offer to compare what they have (NIP-77) and did not get through it: they are asked with a REQ, as
  /// those that do not offer it, until the look is over.
  var plain: Set<RelayURL> = []
  private var lastQuestion = 0

  /// The ids of its queries lie below the machine's own (`SyncMachine.knockID`); the shell counts up from 1.
  mutating func nextID() -> QueryID {
    lastQuestion += 1
    return QueryID(SyncMachine.knockID.raw - lastQuestion)
  }

  /// A relay with no question of its own running that has some left.
  var idleRelay: RelayURL? { questions.keys.sorted().first { !running.values.contains($0) } }

  /// A range of one of its queries ended after so many pages.
  mutating func used(_ pages: Int, for id: QueryID) {
    guard let relay = running[id], questions[relay]?.isEmpty == false else { return }
    questions[relay]?[0].pages -= pages
  }

  /// One of its queries ended: false for anybody else's.
  mutating func answered(_ id: QueryID, _ reasons: [QueryPartialReason]) -> Bool {
    guard let relay = running.removeValue(forKey: id) else { return false }
    // The app was left, or the network went away: the look stops with this input.
    guard !reasons.contains(where: \.isPause) else { return true }
    let gaveWay = givenWay.remove(id) != nil
    let cut = reasons.lazy.compactMap { if case .cut(_, let second) = $0 { second } else { nil } }.first
    let failed = reasons.contains { if case .stopped = $0 { true } else { false } }
    if let cut {
      questions[relay]?[0].until = cut
    } else if !failed {
      questions[relay]?.removeFirst()
    } else if !gaveWay {
      // It does not answer: the others have more to say.
      questions[relay] = []
    }
    if questions[relay]?.first?.pages ?? 1 <= 0 { questions[relay]?.removeFirst() }
    if questions[relay]?.isEmpty == true {
      questions[relay] = nil
      kept.asked.insert(relay)
    }
    return true
  }

  /// Ends, or stops until the next time: the relay it was asking is asked again then.
  mutating func stop() {
    (phase, quiet, relays, new) = (.waits, [], [], [])
    (questions, running, givenWay, plain) = ([:], [:], [], [])
  }
}

extension QueryPartialReason {
  /// The app went to the background, or the network went away.
  fileprivate var isPause: Bool {
    switch self {
    case .paused, .stopped(_, .paused): true
    default: false
    }
  }
}
