import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

/// Which of the shell's sync machines a call or an input is for.
enum SyncLane: Hashable, Sendable {
  case home
  /// The timeline opened as this number (`SideSync`).
  case side(Int)

  func work(_ input: SyncInput) -> Sync.Work {
    switch self {
    case .home: .sync(input)
    case .side(let number): .side(.input(number, input))
    }
  }
}

/// The calls that wait for one sync machine, counted as they were asked and as they were handled.
struct SyncCalls {
  /// `resume()`: a `refresh()` waits for its own to end.
  var resumesAsked = 0
  private(set) var resumesHandled = 0
  /// `fillGap`, and the machine's number of each fill it took (`SyncMachine.fills`), by the call's number, until the
  /// call returns.
  var gapFillsAsked = 0
  private(set) var gapFillsHandled = 0
  var gapFillNumbers: [Int: Int] = [:]
  /// `loadOlder`.
  var endSlices = EndSliceCalls()
  /// `pull()`, until its resume has ended, with the relays it heard of.
  var pulls: [Int: (listener: AsyncStream<RelayAnswers>.Continuation, heard: RelayAnswers)] = [:]
  var lastPull = 0

  /// The machine took `input`; `fillsBefore`: the fills it had taken before.
  mutating func noteHandled(_ input: SyncInput, fillsBefore: Int?, by machine: SyncMachine?) {
    switch input {
    case .resume: resumesHandled += 1
    case .fillGap:
      gapFillsHandled += 1
      if let taken = machine?.fills, taken > (fillsBefore ?? 0) { gapFillNumbers[gapFillsHandled] = taken }
    case .loadOlder: endSlices.noteHandled(machine?.endSlices.count)
    default: break
    }
  }
}

enum SideWork: Sendable {
  case open(Int, TimelineSubject, shownDownTo: Int64?)
  case close(Int)
  case input(Int, SyncInput)
}

/// The numbers of the timelines opened in this run.
struct SideNumbers {
  var asked = 0
  var opened = 0
  /// Machines started: each names its requests apart, so nothing late reaches the next one.
  var machines = 0
  /// When the last discovery for somebody's Home or a list finished: opening it again soon does not ask again.
  var discovered: [TimelineSubject: Instant] = [:]
}

/// A timeline shown in Home's place whose posts are not Home's (docs/spec.md, "Timelines"): a second sync machine,
/// smaller than Home's, over the same sessions, store and input queue. It asks for this timeline's posts only;
/// everything else (queries, lookups, the outbox, AUTH) stays with the home sync.
struct SideSync {
  /// The relays it reads where Home reads the smaller number (`OutboxBudget.relays(mobileData:savesData:mode:)`), and on
  /// mobile data. Those Home reads too cost no socket. Else both together have the number of one.
  static let relays = 10
  static let mobileDataRelays = 4

  /// How far back a search begins: a word is rarer than a relay's posts or somebody's follows.
  static let searchWindow = EndSliceRequest.longest

  let number: Int
  let subject: TimelineSubject
  /// How far down its list went when it was last left; a clean-up raises it (`Sync.cleanUp`).
  var shownDownTo: Int64?
  /// `nil` until it is known whose posts it reads.
  var machine: SyncMachine?
  /// Of a timeline that is not made of people: a hashtag's, a filter's.
  var mask: FilterMask?
  /// Whom the person follows, or the list names, and where they write.
  var result: DiscoveryResult?
  /// A discovery of the person or the list waits to start.
  var discoveryPending = false
  /// The result came from a discovery that did not hear all it asked for, or found no follow list.
  var peopleUnsure = false
  var calls = SyncCalls()
  /// Its requests that have not ended, with their relay.
  var requests: [RequestID: RelayURL] = [:]
  /// The relays left to Home (`Sync.sideRoom`), and how many subscriptions the timeline needed there.
  var needs: [RelayURL: Int] = [:]
  /// The relays of a search of which it is not known yet whether they search at all (NIP-11): no words go there before.
  var asksInformation: Set<RelayURL> = []
  /// Its machine pages nothing: retention may run.
  var retentionReady = false
  var state = SyncState()
  var subscribers: [Int: AsyncStream<SyncState>.Continuation] = [:]

  init(number: Int, subject: TimelineSubject, shownDownTo: Int64?) {
    self.number = number
    self.subject = subject
    self.shownDownTo = shownDownTo
    mask = subject.asked.map(FilterMask.init)
  }

  /// The smaller machine's settings.
  static func config(_ base: SyncConfig, for subject: TimelineSubject) -> SyncConfig {
    var config = base
    (config.knocks, config.looks) = (false, false)
    guard let asked = subject.asked else {
      config.budget.relays = min(relays, base.budget.relays)
      config.budget.mobileData = min(mobileDataRelays, base.budget.mobileData)
      config.budget.socketCap = min(base.budget.socketCap, base.budget.most)
      if case .list = subject { config.readsAccount = false }
      return config
    }
    // As the hashtag's list asks.
    config.budget.isLimited = true
    config.budget.relays = QueryPlanner.ownRelayLimit
    config.budget.mobileData = QueryPlanner.mobileDataOwnRelayLimit
    config.budget.redundancy = 1
    config.mode = .outbox
    config.authorsAreRelays = true
    config.kinds = FilterMask(asked).kinds
    if asked.search != nil {
      config.isSearch = true
      config.initialWindow = searchWindow
    }
    return config
  }
}

extension SyncInput {
  /// It says something about the sessions, the app or what was stored, which every sync machine hears; the others are
  /// for the machine that asked.
  var isForEveryMachine: Bool {
    switch self {
    case .relayStatus, .events, .finished, .routeCannotServe, .routeUsable, .networkPath, .meteredPath, .background,
      .foreground, .mobileData, .slotWanted, .streamServed, .streamInterrupted, .rateLimited, .requestClosed, .heard,
      .requestRetention:
      true
    default: false
    }
  }
}

/// A timeline with posts of its own, as its list asks for them (`Sync.openTimeline`): what `Sync` is to Home. Once it is
/// closed, or another one was opened, every call returns at once and brings nothing.
public final class TimelineSync: Sendable {
  let sync: Sync
  let number: Int
  private var lane: SyncLane { .side(number) }

  init(_ sync: Sync, number: Int) { (self.sync, self.number) = (sync, number) }

  /// The people it shows; `nil` until they are known, and for one that is anybody's.
  public func authors() async -> [PublicKey]? { await sync.sideAuthors(number) }

  /// `Sync.refresh()`.
  @discardableResult func refresh() async -> Int { await sync.refresh(lane) }

  /// `Sync.pull()`.
  public func pull() async -> AsyncStream<RelayAnswers> { await sync.pull(lane) }

  /// `Sync.markStored()`.
  public func markStored() async -> Int { await sync.markStored() }

  /// `Sync.fillGap(_:end:)`.
  @discardableResult public func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
    await sync.fillGap(range, end: end, in: lane)
  }

  /// `Sync.loadOlder(through:span:tapped:below:)`.
  public func loadOlder(
    through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?
  ) async -> EndSliceResult {
    let longest = await sync.sideLongestSlice(number)
    let request = EndSliceRequest(through: through, span: span, tapped: tapped, longest: longest)
    return await sync.loadOlder(request, below: below, in: lane)
  }

  /// `Sync.setGapsOnScreen(_:)`.
  public func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) async {
    await sync.enqueue(lane.work(.gapsOnScreen(ranges)))
  }

  /// Its state, then every new one, until it is closed. `discovery` is about the person or the list: finished once
  /// the people are known, and `followsChanges` counts the newer follow lists.
  public func states() async -> AsyncStream<SyncState> { await sync.sideStates(number) }

  /// Its streams and pages end now.
  public func close() async { await sync.enqueue(.side(.close(number))) }
}
