import AstrenzaCore
import HomeTimeline
import SyncCore
import TimelineRows

/// The end of Home: how far down the list reads the store, and where asking the relays for older posts stands
/// (`EndLoader`).
struct HomeEndState {
  /// Reads the next stored page; it answers with `olderLoaded` or `olderFailed`.
  let read: @MainActor (HomeOlderRequest) -> Void
  /// Asks the relays for a slice; it answers with `olderSliceEnded`.
  let ask: @MainActor (EndSliceRequest) -> Void
  var loader = EndLoader()
  /// What the sync says about it (`HomeEndConditions`).
  var conditions = HomeEndConditions()
  /// The second the list opened at (`HomeStoreWindow.place`).
  var place: Int64?
  /// The oldest second whose posts may show: a stored post below it stands where other authors' posts may be missing.
  var floor: Int64?
  /// The first page arrived, so the end row shows.
  var started = false
  /// Store reads asked, and the one that runs.
  var reads = 0
  var reading: Int?
  /// Why the last read of the store failed.
  var readFailure: String?
  /// The slice that runs, since when, and whether what it brought so far shows already.
  var slice: Slice?
  /// The last slice, until the posts it brought were read.
  var ended: Ended?
  /// The posts the last tap still asks for: it goes on, on mobile data too, until they came or the end stopped.
  var wanted = 0
  /// The slices the last tap may still ask for in a list with a condition, whatever they bring; `nil`: no bound.
  var tapSlices: Int?
  /// The next slice the relays may be asked for takes the posts missing at the end along: the first one, and the first
  /// of each tap. Not every slice, or one silent relay would be waited for again and again.
  var takesMissing = true
  /// The sync stopped: nothing answers any more, and the next run brings another list.
  var stopped = false

  struct Slice {
    let request: EndSliceRequest
    let since: Double
    /// The relays may be asked for it (else it only goes on to what they answered before).
    let mayAsk: Bool
    /// It takes posts missing above it along.
    let takesMissing: Bool
    var shows = false
  }

  /// A slice that ended, with where the end stood before it.
  struct Ended {
    let result: EndSliceResult
    var loader: EndLoader
    var wanted: Int
    var tapSlices: Int?
    let takesMissing: Bool
  }

  /// The loads start when this many screens or less are left below the reader.
  static let nearScreens = 2.0
  /// How long the end waits for a slice's last relays before it shows what the others brought. Posts that arrive later
  /// land where their time puts them, so waiting a little keeps most of a slice in one piece, and one relay that never
  /// answers does not hold up the reader.
  static let slicePatience = 3.0
  /// What one tap brings at least, where a slice holds only a few posts.
  static let tapPosts = 20
}

/// What the end of Home needs to know about the sync.
public struct HomeEndConditions: Hashable, Sendable {
  /// The home sync runs: with no floor then, there is no relay to ask.
  public var started = false
  /// Where the end begins to ask the relays (`SyncState.homeFloor`).
  public var homeFloor: Int64?
  public var pathAvailable = true
  /// A metered path or mobile data mode: only a tap asks the relays.
  public var costly = true
  /// The list is someone's Home or a list of people, and not all of them are known or shown.
  public var people: PeopleNote?
  /// Why there is no relay to ask, where more is known than that.
  public var noRelayReason: String?

  public init() {}
}

// MARK: Loading older posts
/// Home loads older posts by itself (decision 0002, "End slices"): once the end row is within two screens of the
/// reader, the next stored page is read, and when the store holds nothing more above the end's floor, the relays are
/// asked for the next slice of time, whose posts are then read from the store like any other page. One step at a time,
/// each a frame or more after the last. A page lands above the end row, below every post on screen, so it moves none.
///
/// The end's floor keeps the list whole: the store can hold a few authors' much older posts (a profile the user
/// visited), and shown early they would stand where everyone else's posts are missing. It starts a day below the post
/// the list opened at, goes on to where the window's gaps are reported from (`SyncState.homeFloor`) when that is older,
/// and falls with every slice asked. The first slice starts there or at that post, whichever is older: above both, a
/// hole between two posts has its gap row, and one with no post below it is the end's own (`isAtEnd`).
extension HomeTimelineSource {
  /// Makes the list load older posts, with an end row below its posts. Call it before the first page.
  public func loadsOlderPosts(
    read: @escaping @MainActor (HomeOlderRequest) -> Void, ask: @escaping @MainActor (EndSliceRequest) -> Void
  ) {
    end = HomeEndState(read: read, ask: ask)
    if narrow != nil {
      end?.loader = EndLoader(
        emptySlices: HomeNarrowState.fruitlessSlices, ofSearch: subject?.asked?.search != nil)
    }
    // The end's floor bounds what is appended; a cap would only stop the list.
    materializer.rowCap = .max
  }

  public func setEndConditions(_ conditions: HomeEndConditions) {
    guard let old = end?.conditions, old != conditions else { return }
    end?.conditions = conditions
    rest.wake()
  }

  /// The first page was handed over, read around second `place` and down to `floor`.
  func startEnd(at place: Int64?, downTo floor: Int64? = nil) {
    guard end != nil else { return }
    end?.started = true
    end?.place = place
    guard let floor = floor ?? place.map({ HomeStoreReads.floor(below: $0) }) else { return }
    lowerEnd(to: floor)
    materializer.setAppendFloor(end?.floor)
  }

  private func lowerEnd(to second: Int64) {
    let floor = min(end?.floor ?? second, second)
    end?.floor = floor
  }

  /// The end row was tapped: it tries again, or on mobile data loads what one tap asks for.
  func tapEnd() {
    guard let state = end, endRow(state).isTappable else { return }
    end?.readFailure = nil
    end?.wanted = HomeEndState.tapPosts
    end?.ended?.wanted = HomeEndState.tapPosts
    if narrow != nil {
      end?.tapSlices = HomeNarrowState.fruitlessSlices
      // The slice before the tap is still to be counted.
      end?.ended?.tapSlices = HomeNarrowState.fruitlessSlices + 1
    }
    end?.loader.tapped()
    end?.ended?.loader.tapped()
    end?.takesMissing = true
  }

  /// What the reader comes near loads, once the tick's rows are laid out.
  func loadNearby() {
    stepEnd()
    stepProfile()
  }

  /// The next step: none while one runs, while a relaunch's restore waits for its row, or while the reader is far from
  /// the end.
  func stepEnd() {
    guard let state = end, state.started, !state.stopped, state.reading == nil, pendingRestore == nil,
      materializer.shape.tail.read == nil
    else { return }
    guard state.wanted > 0 || isNear(Self.gapRowID) else { return }
    if materializer.tailUnread(downTo: state.floor) {
      guard state.readFailure == nil else { return }
      return readOlder(state)
    }
    if let slice = state.slice {
      guard !slice.shows, currentTime - slice.since >= HomeEndState.slicePatience else { return }
      end?.slice?.shows = true
      return lowerEnd(to: slice.request.through - slice.request.span)
    }
    countShown()
    if let counted = end { askOlder(counted) }
  }

  /// Whether the reader is close enough to `row`, or past it, for what belongs there to load.
  func isNear(_ row: TimelineRowID) -> Bool {
    (growthHold?.screens(to: row)).map { $0 <= HomeEndState.nearScreens } ?? false
  }

  private func readOlder(_ state: HomeEndState) {
    guard materializer.beginRead(of: .tail, floor: state.floor) else { return }
    end?.reads += 1
    let number = state.reads + 1
    end?.reading = number
    state.read(HomeOlderRequest(below: materializer.shape.lowest.lower, floor: state.floor, number: number))
  }

  private func askOlder(_ state: HomeEndState) {
    guard let homeFloor = state.conditions.homeFloor else {
      end?.wanted = 0
      return
    }
    // Down to there every hole has its gap row, so what the store holds shows before any relay is asked: offline and
    // on mobile data the first slice, which starts at `homeFloor`, only waits.
    if let floor = state.floor, homeFloor < floor { return lowerEnd(to: homeFloor) }
    guard
      state.wanted > 0
        || state.loader.asksByItself(
          now: Self.instant(currentTime), pathAvailable: state.conditions.pathAvailable, foreground: true,
          costly: state.conditions.costly)
    else { return }
    let from = min(homeFloor, state.place ?? homeFloor)
    // Where the relays may not be asked, a slice only goes on to what they answered before: a hole would stop it.
    let mayAsk = state.conditions.pathAvailable && (state.wanted > 0 || !state.conditions.costly)
    let missing = mayAsk && state.takesMissing ? gapsAtEnd().map(\.upperBound).max() : nil
    guard let request = end?.loader.nextSlice(lowest: from, missing: missing, tapped: state.wanted > 0) else {
      end?.wanted = 0
      return
    }
    if state.floor == nil {
      // An empty list so far: from here on its floor falls with the slices.
      lowerEnd(to: from)
      materializer.setAppendFloor(from)
    }
    end?.slice = HomeEndState.Slice(
      request: request, since: currentTime, mayAsk: mayAsk, takesMissing: missing != nil)
    state.ask(request)
  }

  /// The page a read asked for: its posts apply in the next tick, below the last post.
  public func olderLoaded(_ page: HomeOlderPage, for request: HomeOlderRequest) {
    guard end?.reading == request.number else { return }
    end?.reading = nil
    var update = materializer.applyRead(
      of: .tail, page: page.events, context: page.context, reachedEnd: page.reachedEnd, muted: ruling(page.muted),
      readTo: page.readTo)
    wait(for: page.waiting)
    (update.appended, update.loaded) = (update.loaded, [])
    if !update.isEmpty { pending.append(update) }
    check(page.muted)
  }

  public func olderFailed(_ reason: String, for request: HomeOlderRequest) {
    guard end?.reading == request.number else { return }
    end?.reading = nil
    end?.readFailure = reason
    end?.wanted = 0
    materializer.failRead(of: .tail)
  }

  /// The slice asked for ended. Its times are the sync's; the loader reads the list's clock, so they are carried over
  /// as what is left of them.
  public func olderSliceEnded(_ result: EndSliceResult, for request: EndSliceRequest) {
    guard let state = end, let slice = state.slice, slice.request == request else { return }
    rest.wake()
    end?.slice = nil
    guard result.outcome != .syncStopped else {
      end?.stopped = true
      return
    }
    var ended = result
    ended.endedAt = Self.instant(currentTime)
    if case .waitingForBackoff(let until) = result.outcome {
      let left = until.milliseconds - result.endedAt.milliseconds
      ended.outcome = .waitingForBackoff(until: Self.instant(currentTime + Double(max(0, left)) / 1000))
    }
    let last = HomeEndState.Ended(
      result: ended, loader: state.loader, wanted: state.wanted, tapSlices: state.tapSlices,
      takesMissing: slice.takesMissing)
    // How many of them a list with a condition shows is known once they were read (`countShown`).
    goOn(from: last, posts: result.posts, shown: narrow == nil ? result.posts : 0)
    if case .answered = result.outcome { end?.ended = last }
    if let down = result.askedDownTo {
      lowerEnd(to: down)
      if slice.mayAsk { end?.takesMissing = false }
    }
  }

  /// Where the end stands after a slice with `posts` posts, `shown` of them for the tap.
  private func goOn(from last: HomeEndState.Ended, posts: Int, shown: Int) {
    var loader = last.loader
    loader.ended(last.result, posts: posts, stored: narrow == nil ? nil : last.result.posts)
    end?.loader = loader
    let slices = last.tapSlices.map { $0 - 1 }
    end?.tapSlices = slices
    // A slice that takes missing posts along holds posts already shown, so its count says nothing about the tap's.
    end?.wanted =
      loader.state == .idle && slices != 0 ? max(0, last.wanted - (last.takesMissing ? 0 : shown)) : 0
  }

  /// The posts of the last slice were read: from here on those the list left out for a mute do not count, or an end
  /// with only muted posts below it would load on and on, and a tap would bring nothing. The sync cannot tell, since it
  /// knows no mutes, and its count stops at a few, so what the list took counts when that is more. Nor does it know a
  /// condition: only what the list took counts then.
  private func countShown() {
    guard let last = end?.ended else { return }
    end?.ended = nil
    let slice = last.result.slice
    let shown = materializer.order.count { slice.contains($0.createdAt) }
    guard narrow == nil else { return goOn(from: last, posts: shown, shown: shown) }
    let hidden = materializer.hidden.values.count { slice.contains($0.order.createdAt) }
    guard hidden > 0 else { return }
    let posts = max(shown, last.result.posts - hidden)
    goOn(from: last, posts: posts, shown: posts)
  }

  private static func instant(_ seconds: Double) -> Instant { Instant(milliseconds: Int64(seconds * 1000)) }

  // MARK: Posts missing at the end

  /// Whether the gap over `range` is the end's to load: no post stands below it, in the list or, before the first slice,
  /// unread in the store. It has no row then: the end row says what is going on, and its loads bring the posts. What
  /// they could not bring gets its row once older posts stand below it. The posts of a running slice right below the gap
  /// do not count yet: the gap grows by that slice when the same relay misses it too.
  func isAtEnd(_ range: ClosedRange<Int64>) -> Bool {
    guard let end, loadingGaps[range.lowerBound] == nil else { return false }
    var lowest = range.lowerBound
    if let slice = end.slice?.request, slice.through >= lowest - 1 { lowest = min(lowest, slice.through - slice.span) }
    if end.loader.askedDownTo == nil, end.slice == nil {
      let floor = [end.floor, end.conditions.homeFloor].compactMap(\.self).min()
      guard !materializer.tailUnread(downTo: floor) else { return false }
    }
    return materializer.order.last.map { $0 < HomeGapKeys.key(lowest) } ?? true
  }

  /// The gaps the sync reports that have no row because the end loads them.
  func gapsAtEnd() -> [ClosedRange<Int64>] {
    end == nil ? [] : reportedGaps.filter(isAtEnd)
  }

  // MARK: The end row

  /// What the end row says now.
  func endRow(_ state: HomeEndState) -> TimelineEnd {
    let shown = endRowIgnoringGaps(state)
    switch state.conditions.people {
    case nil: break
    // It is always so with this list, and no news where the row says what loads or failed.
    case .hidesPeople?: if shown == .more || shown == .exhausted { return .people(.hidesPeople, loading: false) }
    case .namesNobody(let hiding)?: return .people(.namesNobody(hiding: hiding), loading: false)
    case let note?: return .people(note, loading: shown.isLoading)
    }
    // The end asked for these posts already and went on without them.
    guard shown == .loading || shown == .more, !state.takesMissing, let asked = state.loader.askedDownTo,
      gapsAtEnd().contains(where: { $0.upperBound > asked })
    else { return shown }
    return shown == .loading ? .loadingPartly : .failed(TimelineEnd.partlyReason)
  }

  private func endRowIgnoringGaps(_ state: HomeEndState) -> TimelineEnd {
    if let failure = state.readFailure { return .failed(failure) }
    if state.slice != nil || materializer.tailUnread(downTo: state.floor) || state.wanted > 0 { return .loading }
    guard state.conditions.homeFloor != nil else {
      if !state.conditions.pathAvailable { return .failed(HomeGapReason.text(.noConnection)) }
      return state.conditions.started ? .failed(state.conditions.noRelayReason ?? Self.noRelayReason) : .loading
    }
    return endRow(state.loader.state, state.conditions)
  }

  private func endRow(_ loader: EndLoader.State, _ conditions: HomeEndConditions) -> TimelineEnd {
    switch loader {
    case .idle, .asking, .waiting(.busy), .waiting(.background): return .loading
    case .waiting(.offline): return .failed(HomeGapReason.text(.noConnection))
    case .waiting(.meteredPath), .waiting(.mobileData): return conditions.costly ? .more : .loading
    case .waiting(.relaysCannotServe): return .failed(HomeGapReason.text(.refused))
    case .waitingForBackoff: return .failed(String(localized: "The relays asked to wait a little"))
    case .stopped(let second, let holes): return .quiet(downTo: second, partly: holes)
    case .failed(let stop): return .failed(HomeGapReason.text(stop))
    case .reachedOldest: return .exhausted
    case .noRelay: return .failed(conditions.noRelayReason ?? Self.noRelayReason)
    }
  }

  static var noRelayReason: String { String(localized: "No relay to ask") }

  /// Whether this tick has end row work: the row to insert, or what it says changed.
  var endRowPending: Bool {
    guard let end, end.started else { return false }
    guard case .end(let shown) = modelsByID[Self.gapRowID]?.content else { return true }
    return shown != endRow(end)
  }

  /// The end row in this tick's batch: inserted with the first rows, below every other; else updated in place.
  func applyEndRow(_ builder: inout HomeBatchBuilder) {
    guard endRowPending, let end else { return }
    let content = TimelineRowContent.end(endRow(end))
    if let shown = modelsByID[Self.gapRowID] {
      shown.resolve(content)
      builder.updated.insert(Self.gapRowID)
      return
    }
    let model = TimelineRowModel(
      id: Self.gapRowID, content: content, hasRoomBelow: true, narrowedTo: narrow?.condition)
    rows.append(model)
    modelsByID[model.id] = model
    builder.inserted.append(model.id)
    rebuildIndex()
  }

  /// The rows below the last post (gap rows at the end of what is loaded, then the end row): an older page lands above
  /// them, so its batch names them as the rows it fills, and the post above keeps its place when one of them is the row
  /// the list keeps.
  func rowsBelowLastPost() -> [TimelineRowID] {
    rows.reversed().prefix { !$0.content.isPost }.map(\.id).filter { $0 != ProfileListState.headerRowID }
  }
}
