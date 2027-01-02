import Foundation
import HomeTimeline
import NostrKit
import Observation
import SyncCore
import TimelineRows

/// A post's detail as the rows of a timeline's list, so what arrives late moves the post being read as little as in Home
/// (TL-1): one batch in a frame, every change of a height declared, and none while the list decelerates.
///
/// The detail opens with its post at the top edge, which holds it there until the user moves the list. From then on the
/// post stays where it is while it begins in the upper half of the screen, whatever arrives above or below it; else the
/// row at the top edge stays, as in Home, also when the conversation gives it another place.
@MainActor @Observable
public final class PostThreadRows: TimelineSource {
  public let diagnosticsName = "post"
  public private(set) var rowIDs: [TimelineRowID] = []
  @ObservationIgnored private var rows: [TimelineRowID: TimelineRowModel] = [:]
  @ObservationIgnored private let source: PostThreadSource
  @ObservationIgnored private let host: HomeSourceHost
  @ObservationIgnored private let rest: FrameRest
  /// What asking the relays for replies is doing.
  public var status = ConversationWalk.Status.looking
  /// The user opened the "N earlier posts".
  public private(set) var showsEarlier = false
  /// The posts above the opened one that were on the screen. They do not collapse any more: the reader may be at them.
  @ObservationIgnored private var seenParents: Set<TimelineRowID> = []
  /// The rows whose quote card stays as it is until they left the screen, because the words under it are being read
  /// (`HomeTimelineSource.queueQuote(of:now:)` is Home's).
  @ObservationIgnored private var keptQuotes: Set<TimelineRowID> = []
  /// The opened post's cards and pictures that take another height in the batch about to apply, without a tap.
  @ObservationIgnored private var grownParts: Set<TimelineRowID> = []
  /// Pull to refresh: asks the relays, tells the round what it hears, and returns once that is over and what they sent by
  /// then was read. `false`: the store cannot be read, which the screen says; what came of the pull nobody knows.
  @ObservationIgnored public var refreshAction: (@MainActor (PullRound) async -> Bool)?
  public let pulls: ListPulls?
  /// The row under the replies was tapped.
  @ObservationIgnored public var askAgain: (@MainActor () -> Void)?
  /// The list of who did something with the post was asked for, or, without a part, the emoji to react with.
  @ObservationIgnored public var openReactions: (@MainActor (PostReactionsPart?) -> Void)?
  @ObservationIgnored public var openEmojiSet: (@MainActor (EventCoordinate) -> Void)?

  /// Something the rows show changed since the last batch.
  @ObservationIgnored private var isStale = true { didSet { if isStale { rest.wake() } } }
  @ObservationIgnored public private(set) var currentTime: Double
  @ObservationIgnored private var observers: [Int: @MainActor (TimelineApplyBatch) -> Void] = [:]
  @ObservationIgnored private var lastObserver = 0
  /// The opened post is at its place and the user has not moved the list.
  @ObservationIgnored private var isHeld = true
  @ObservationIgnored private var heldID: TimelineRowID?
  @ObservationIgnored private var window: TimelineResolveWindow?
  @ObservationIgnored private var isMoving = false
  public private(set) var pendingRestore: TimelineAnchor? { didSet { rest.wake() } }
  @ObservationIgnored public private(set) var pendingRestoreHolds = false
  @ObservationIgnored public var readingAnchor: TimelineAnchor?
  @ObservationIgnored public weak var rowPlacement: (any TimelineRowPlacement)?
  @ObservationIgnored public weak var growthHold: (any TimelineGrowthHold)? {
    didSet {
      showsAgain()
      rest.wake()
    }
  }
  public private(set) var isRefreshing = false

  /// Parents stay in view up to this many; from one more on, those above the nearest `nearParents` collapse, as far as
  /// none of them was on the screen.
  static let openParents = 3
  static let nearParents = 2
  static let earlierID = TimelineRowID("post-earlier")
  static let reactionsID = TimelineRowID("post-reactions")
  static let repliesID = TimelineRowID("post-replies")
  static let endID = TimelineRowID("post-end")

  public init(_ source: PostThreadSource, host: HomeSourceHost) {
    self.source = source
    self.host = host
    rest = FrameRest(host.frames)
    pulls = ListPulls(host.pulls)
    currentTime = host.clock()
  }

  public func row(_ id: TimelineRowID) -> TimelineRowModel? { rows[id] }

  // MARK: Frames

  /// While the screen shows.
  public func start() {
    host.frames.start { [weak self] now in self?.tick(now: now) }
    rest.wake()
  }

  public func stop() { host.frames.stop() }

  public func wakeFrames() { rest.wake() }

  func tick(now: Double) {
    currentTime = now
    _ = growthHold?.pollMomentum()
    noteSeenParent()
    if keptQuotes.contains(where: { !isOnScreen($0) }) { isStale = true }
    let wasStale = isStale
    if isStale, growthHold?.holdsStructure() != true { apply() }
    feedResolvers()
    rest.ticked(isIdle: !wasStale && !isRefreshing && growthHold?.isAtRest != false)
  }

  /// The rows on screen and near it, or where the list will stop, and whether it moves.
  private func feedResolvers() {
    let state = growthHold?.scrollState ?? .atRest
    let moves = state.tracking || state.decelerating
    if moves != isMoving {
      isMoving = moves
      source.moving(moves)
    }
    guard let now = growthHold?.resolveWindow(), now != window else { return }
    window = now
    let visible = Set(now.visible.compactMap { rows[$0]?.threadRow?.wanted })
    // An opened post may be several rows, of which some show.
    var known = visible
    let near = now.ahead.compactMap { rows[$0]?.threadRow?.wanted }.filter { known.insert($0).inserted }
    source.shows(Array(visible), near: near)
  }

  // MARK: Rows

  /// The rows as they should be now. What is read here is watched: a change of it makes the rows stale.
  private func current() -> [(id: TimelineRowID, row: PostThreadRow)] {
    withObservationTracking {
      list()
    } onChange: { [weak self] in
      // Called on the main actor, as everything read here belongs to it.
      MainActor.assumeIsolated { self?.isStale = true }
    }
  }

  private func list() -> [(id: TimelineRowID, row: PostThreadRow)] {
    guard let thread = source.thread else { return [] }
    var list: [(id: TimelineRowID, row: PostThreadRow)] = []
    let parents = thread.parents.dropFirst(collapsedCount(of: thread.parents))
    let collapses = parents.count < thread.parents.count
    if collapses { list.append((Self.earlierID, .earlier(count: thread.parents.count - parents.count))) }
    for (index, parent) in parents.enumerated() {
      list.append((HomeTimelineSource.rowID(parent.id), .parent(place(parent), continues: collapses || index > 0)))
    }
    let opened = place(thread.opened)
    list += PostThreadRow.opened(opened, isReply: !thread.parents.isEmpty) { source.post($0) }
    if opened.post != nil {
      list.append((Self.reactionsID, .reactions(source.reactions.shown(on: thread.opened.id))))
    }
    let isEmpty = thread.replies.isEmpty
    list.append((Self.repliesID, .replies(.init(status: status, isEmpty: isEmpty, count: replyCount(thread)))))
    for reply in thread.replies {
      list.append((HomeTimelineSource.rowID(reply.id), .reply(place(reply))))
    }
    list.append((Self.endID, .end(status)))
    return list
  }

  /// Those found, or as many as a relay says where not all were fetched.
  private func replyCount(_ thread: PostThread) -> Int {
    let found = thread.replies.count { $0.missing == nil }
    return status == .complete ? found : max(found, source.reactions.counted.replies ?? 0)
  }

  /// How many of the posts above the opened one collapse: those above the nearest, and above every one that was on the
  /// screen. One alone does not, as its row would take the room of a post to hide a post.
  private func collapsedCount(of parents: [PostThread.Entry]) -> Int {
    guard !showsEarlier, parents.count > Self.openParents else { return 0 }
    let seen = parents.firstIndex { seenParents.contains(HomeTimelineSource.rowID($0.id)) } ?? parents.count
    let count = min(seen, parents.count - Self.nearParents)
    return count > 1 ? count : 0
  }

  /// The uppermost post above the opened one that shows now: the row below it begins under the top edge. Every frame,
  /// as a flick may only pass it.
  private func noteSeenParent() {
    guard !showsEarlier, pendingRestore == nil, let rowPlacement, let openedID else { return }
    for (id, below) in zip(rowIDs, rowIDs.dropFirst()) {
      guard id != openedID else { return }
      if id != Self.earlierID, let offset = rowPlacement.rulerOffset(of: below), offset > 1 {
        seenParents.insert(id)
        return
      }
    }
  }

  private func place(_ entry: PostThread.Entry) -> PostThreadPlace {
    PostThreadPlace(entry: entry, post: entry.missing == nil ? source.post(entry.id) : nil)
  }

  /// Everything that changed, as one batch.
  private func apply() {
    isStale = false
    let next = current()
    let ids = next.map(\.id)
    guard !ids.isEmpty else { return }
    let shown = rowIDs
    let batch = change(to: next, ids)
    guard !batch.insertedIDs.isEmpty || !batch.removedIDs.isEmpty || !batch.updatedIDs.isEmpty else { return }
    rowIDs = ids
    window = nil
    // Another post is the opened one once a repost is known to repost it.
    if shown.isEmpty || (isHeld && openedID != heldID) { holdOpened() } else { keepPlace(batch, shown) }
    for (_, observer) in observers.sorted(by: { $0.key < $1.key }) { observer(batch) }
  }

  /// Brings the rows to `next`, whose ids are `ids`, and says what that changes.
  private func change(to next: [(id: TimelineRowID, row: PostThreadRow)], _ ids: [TimelineRowID]) -> TimelineApplyBatch
  {
    var (inserted, removed): ([TimelineRowID], [TimelineRowID]) = ([], [])
    // A row that changes its place leaves and comes in again: the list moves none.
    for change in ids.difference(from: rowIDs) {
      switch change {
      case .insert(_, let id, _): inserted.append(id)
      case .remove(_, let id, _): removed.append(id)
      }
    }
    for id in removed {
      rows[id] = nil
      keptQuotes.remove(id)
    }
    grownParts = []
    var updated: Set<TimelineRowID> = []
    var heights: [TimelineRowID: Double?] = [:]
    for (id, row) in next {
      guard let model = rows[id], let shown = model.threadRow else {
        rows[id] = TimelineRowModel(id: id, content: .thread(row))
        continue
      }
      let row = asDrawn(row, over: shown, in: id)
      guard shown != row else { continue }
      updated.insert(id)
      if !shown.keepsHeight(as: row) { heights.updateValue(nil, forKey: id) }
      if row.growsByItself(after: shown) { grownParts.insert(id) }
      model.resolve(.thread(row))
    }
    return TimelineApplyBatch(
      time: currentTime, rowIDs: ids, insertedIDs: inserted, removedIDs: removed, updatedIDs: updated,
      heightChanges: heights)
  }

  // MARK: The opened post's place

  private var openedID: TimelineRowID? { (source.thread?.opened.id).map(HomeTimelineSource.rowID) }

  /// Opens the list with the post at its top edge.
  private func holdOpened() {
    guard let openedID else { return }
    heldID = openedID
    (pendingRestore, pendingRestoreHolds) = (TimelineAnchor(rowID: openedID, offset: 0), true)
  }

  /// A list that shows rows another one showed before begins where that one was.
  private func showsAgain() {
    guard growthHold != nil, pendingRestore == nil, !rowIDs.isEmpty else { return }
    window = nil
    if isHeld { return holdOpened() }
    (pendingRestore, pendingRestoreHolds) = (readingAnchor, false)
  }

  /// The batch about to apply leaves what is read where it is on the screen. `shown`: the rows until now, by which it is
  /// told what that is and where.
  private func keepPlace(_ batch: TimelineApplyBatch, _ shown: [TimelineRowID]) {
    guard !isHeld, pendingRestore == nil, let kept = rowToKeep(batch, shown),
      let offset = rowPlacement?.rulerOffset(of: kept)
    else { return }
    (pendingRestore, pendingRestoreHolds) = (TimelineAnchor(rowID: kept, offset: offset), false)
  }

  public func didRestore() { pendingRestore = nil }

  public func restoredReferenceEnded(_ reason: RestoredReferenceEnd) {
    // The opened post's row leaves only for that of another opened post.
    if reason != .removed { isHeld = false }
  }

  // MARK: Taps

  public func perform(_ action: TimelineRowAction) {
    switch action {
    case .conversation(.showEarlier): showsEarlier = true
    case .conversation(.showParent): showParent()
    case .conversation(.askAgain): askAgain?()
    case .conversation(.showPeople(let part)): openReactions?(part)
    case .conversation(.chooseReaction): openReactions?(nil)
    case .conversation(.showEmojiSet(let set)): openEmojiSet?(set)
    default: source.perform(action)
    }
  }

  private func showParent() {
    guard let parent = source.thread?.parents.last else { return }
    isHeld = false
    (pendingRestore, pendingRestoreHolds) = (
      TimelineAnchor(rowID: HomeTimelineSource.rowID(parent.id), offset: 0), false
    )
  }

  public func refresh() {
    guard let refreshAction, !isRefreshing, let pulls else { return }
    isRefreshing = true
    // Whoever pulls asks for all that waits.
    if !keptQuotes.isEmpty { (keptQuotes, isStale) = ([], true) }
    let round = pulls.begin()
    let (posts, reactions) = found
    Task {
      let isRead = await refreshAction(round)
      round.hear(.ended)
      round.hear(.seen)
      isRefreshing = false
      guard isRead, let answer = round.answer else { return }
      let now = found
      let isMore = if let reactions { now.reactions?.hasMore(than: reactions) == true } else { false }
      pulls.end(answer, hasNew: isMore || !now.posts.isSubset(of: posts))
    }
  }

  /// What a pull can bring: the posts that are there, and what people did with the opened one.
  private var found: (posts: Set<EventID>, reactions: PostThreadReactions?) {
    guard let thread = source.thread else { return ([], nil) }
    let posts = (thread.parents + [thread.opened] + thread.replies).filter { $0.missing == nil }
    return (Set(posts.map(\.id)), source.reactions.shown(on: thread.opened.id))
  }

  // MARK: The list

  @discardableResult
  public func addApplyObserver(_ handler: @escaping @MainActor (TimelineApplyBatch) -> Void) -> Int {
    lastObserver += 1
    observers[lastObserver] = handler
    return lastObserver
  }

  public func removeApplyObserver(_ token: Int) { observers[token] = nil }
  public func didApplyScroll(_ id: Int) {}
  public var waitingLateCount: Int { 0 }
  public func showWaitingChanges() {}
  public var showsWaitingRequested: Bool { false }
  public var hasUnappliedChanges: Bool { isStale }
}

extension TimelineRowModel {
  /// What it shows in a post's detail.
  var threadRow: PostThreadRow? {
    if case .thread(let row) = content { row } else { nil }
  }
}

extension PostThreadRows {
  /// The first who did `part` with the opened post, for the menu of its chip, and how many did.
  public func people(of part: PostReactionsPart) -> (first: [(person: PublicKey, profile: HomeProfile?)], count: Int) {
    guard let id = source.thread?.opened.id else { return ([], 0) }
    let people = source.reactions.people(of: part, on: id)
    return (people.prefix(PostReactions.namedOfEach).map { ($0, source.profile(of: $0, in: part)) }, people.count)
  }

  /// The set of emoji these reactions are from, when one of them says so, and its maker as far as they are known.
  public func emojiSet(of part: PostReactionsPart) -> (address: EventCoordinate, maker: HomeProfile?)? {
    source.reactions.set(of: part).map { ($0, source.profile(of: $0.pubkey)) }
  }

  /// The list keeps the row at its top edge by itself, which moves what is read in four cases. A parent that shows
  /// there and grows would push the opened post down, and so would a card of the opened post the words under it. With
  /// the reactions there the first reply is what is read, and they would push it down. A reply gets another place when
  /// the post it answers arrives and has its place elsewhere: the list takes its row for removed, and would keep the
  /// next one.
  private func rowToKeep(_ batch: TimelineApplyBatch, _ shown: [TimelineRowID]) -> TimelineRowID? {
    let stays = Set(batch.rowIDs)
    let top = readingAnchor?.rowID
    if top == Self.reactionsID || top == Self.repliesID {
      return shown.drop { $0 != Self.repliesID }.dropFirst().first { stays.contains($0) && $0 != Self.endID }
    }
    if let openedID, let screens = growthHold?.screens(to: openedID), (0...0.5).contains(screens + 1) {
      return openedID
    }
    if let top, grownParts.contains(top), HomePost.isReadBelowItsTop(rowPlacement?.rulerOffset(of: top)),
      let under = shown.drop(while: { $0 != top }).dropFirst().first, stays.contains(under), isOnScreen(under)
    {
      return under
    }
    return top.flatMap { batch.removedIDs.contains($0) && stays.contains($0) ? $0 : nil }
  }

  /// `row` as the list draws it over `shown`: with the quote card it has while another one waits.
  private func asDrawn(_ row: PostThreadRow, over shown: PostThreadRow, in id: TimelineRowID) -> PostThreadRow {
    let waited = keptQuotes.remove(id) != nil
    // A long conversation has few rows on the screen: the others are not laid out for this.
    guard isOnScreen(id), let post = row.post, let before = shown.post, post.changesQuote(of: before),
      waited || HomePost.isReadBelowItsTop(rowPlacement?.rulerOffset(of: id))
    else { return row }
    keptQuotes.insert(id)
    return row.with(post.keepingQuote(of: before))
  }

  private func isOnScreen(_ id: TimelineRowID) -> Bool { growthHold?.isOnScreen(.row(id)) == true }
}
