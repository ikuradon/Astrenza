import HomeTimeline
import NostrKit
import ResolverCore
import TimelineRows

/// A profile list (decision 0002, "Profiles"): a bounded home source over one author (`TimelineUpdates.bounded`) on a
/// screen that counts no unread posts, with the profile's header as its first row and the end row as its last. Every
/// timeline rule holds unchanged; what differs:
/// - the header and the end row apply with the first tick; the header's resolves (its kind 0 and kind 3, its address's
///   check, its pictures) draw in the room it has, and the end row's states are content-only;
/// - the bio's "more" and "less" change the header's height, declared and measured in the batch that applies
///   it (`heightChanges[header] = nil`), never during a momentum; so is the line more it has for somebody the user gave a
///   name (`setPetnames(_:)`), and the room it has for what they write of themselves (`ProfileRoom`);
/// - a post newer than every shown post lands between the header and the first post, a boundary between two shown
///   rows, so it is a late insert (R11) instead of a top insert (the bounded rule), and nothing counts as new or unread
///   (the screen's);
/// - the posts of an older page land above the end row, and the batch names the end row as the gap row it fills, so
///   when the end row is the anchor the post above it stays.
extension HomeTimelineSource {
  /// A profile list of `header`'s author: its header first, its end row last, and of the posts those `tab` lists. `account`: the account that reads it.
  public convenience init(
    profile header: ProfileHeader, tab: ProfileListTab, account: PublicKey? = nil, mutes: MuteRules = .none,
    mutant: HomeTimelineMutant? = nil, host: HomeSourceHost
  ) {
    var materializer = HomeMaterializer(
      authors: [header.author], rowCap: .max, includesReplies: tab.includesReplies)
    materializer.only = tab.condition
    // A muted person's own profile keeps their posts: whoever opens it came to look at them.
    materializer.collapsesMuted = mutes.people.contains(header.author)
    self.init(
      materializer: materializer,
      updates: .bounded, screen: TimelineScreen(countsUnread: false), account: account,
      profile: ProfileListState(row: ProfileHeaderRow(header: header, tab: tab)), diagnosticsName: "profile",
      mutes: mutes, mutant: mutant, host: host)
  }

  /// The list of what others wrote to `account` or did with its posts (docs/spec.md, "Mentions"): anyone's posts, and
  /// rows of who reacted to a post or reposted it (`HomeActivityRows`). Which events count is `MentionsFeed`'s to say.
  public convenience init(
    mentionsOf account: PublicKey, grouping: HomeActivityGrouping = .adjacent, mutes: MuteRules = .none,
    mutant: HomeTimelineMutant? = nil, host: HomeSourceHost
  ) {
    self.init(
      materializer: HomeMaterializer(authors: nil, rowCap: .max, activityAccount: account, grouping: grouping),
      updates: .bounded, screen: TimelineScreen(countsUnread: false), account: account,
      profile: ProfileListState(row: nil), diagnosticsName: "mentions", mutes: mutes, mutant: mutant, host: host)
  }

  /// The list of anyone's posts with a hashtag (docs/spec.md, "Search and hashtags"). Which events have it is the
  /// caller's to say (`PostListSubject`).
  public convenience init(
    hashtag: String, account: PublicKey? = nil, mutes: MuteRules = .none, mutant: HomeTimelineMutant? = nil,
    host: HomeSourceHost
  ) {
    var materializer = HomeMaterializer(authors: nil, rowCap: .max)
    // Whoever opens a muted hashtag came to look at it, as with a muted person's profile.
    materializer.collapsesMuted = mutes.isMuted(hashtag: hashtag)
    self.init(
      materializer: materializer, updates: .bounded, screen: TimelineScreen(countsUnread: false), account: account,
      profile: ProfileListState(row: nil, hashtag: hashtag), diagnosticsName: "hashtag", mutes: mutes, mutant: mutant,
      host: host)
  }

  /// The screen shows a header above the rows.
  var hasHeader: Bool { profile?.row != nil }

  /// Applies `change` to the header; it shows in the next tick, as a content-only resolve.
  func updateHeader(_ change: (inout ProfileHeader) -> Bool) {
    guard var state = profile, var row = state.row, change(&row.header) else { return }
    (state.row, state.headerChanged) = (row, true)
    profile = state
  }

  /// The relays answered what the header waited for, or nobody did: what is stored by now, and nothing more comes.
  public func headerAnswered(_ stored: [Event]) {
    updateHeader { header in
      let wasAwaited = header.isAwaited
      header.isAwaited = false
      return header.ingest(stored) || wasAwaited
    }
  }

  /// The bio opens or closes in the next tick that holds no structure (a tap ends a momentum).
  public func setBioOpen(_ open: Bool) {
    guard var state = profile, let row = state.row, (row.openedBio != nil) != open || state.bioRequest != nil else {
      return
    }
    state.bioRequest = open ? .open : .close
    profile = state
  }

  /// What loading older posts is doing; the end row says it in the next tick.
  public func setEnd(_ end: TimelineEnd) {
    changeProfile { $0.end = end }
  }

  /// The stretches between shown posts whose posts may be missing (`ProfileCoverage.holes`), each asked for once as the
  /// reader comes near it; `again`: also those asked before (a pull to refresh).
  public func setHoles(_ holes: [ClosedRange<Int64>], again: Bool = false) {
    profile?.holes = holes
    if again { profile?.askedHoles = [] }
  }

  /// Applies `change` to the list's state, noting whether what the end row says changed.
  private func changeProfile(_ change: (inout ProfileListState) -> Void) {
    guard var state = profile else { return }
    let before = state.shownEnd
    change(&state)
    if state.shownEnd != before { state.endChanged = true }
    profile = state
  }

  /// The tab the header shows as selected.
  public func setTab(_ tab: ProfileListTab) {
    guard var state = profile, let row = state.row, row.tab != tab else { return }
    state.row?.tab = tab
    state.headerChanged = true
    profile = state
  }

  /// The header's kind 0 and kind 3 among what the store inserted or what was read for it.
  func ingestHeader(_ events: [Event]) {
    updateHeader { $0.ingest(events) }
  }

  /// What resolvers brought for the header.
  func applyHeader(_ results: [ResolveResult]) {
    updateHeader { $0.apply(results) }
  }

  /// The profile's actions: the bio's "more" and "less" and the tab reach the model, which sets them on every list.
  func performProfile(_ action: TimelineRowAction) {
    switch action {
    case .expandBio(let open): profile?.actions?(.expandBio(open))
    case .showTab(let tab): profile?.actions?(.showTab(tab))
    case .showPage(let page): profile?.actions?(.showPage(page))
    case .showPeople(let post, let part): profile?.actions?(.showPeople(post, part))
    case .load, .revealPost, .revealQuote, .hide, .conversation: break
    }
  }

  /// The end row's load begins on a list that shows no post (the profile's first load, scenario "first open"): until it
  /// ended (`endFillEnded()`), every post the list takes is its fill, wherever its order puts it, applied at once and
  /// held only during a momentum, and the batch names the end row as the row it fills, so the header stays when the end
  /// row is the anchor. Without it the first batch would append, and every later one, newer, would wait under R11
  /// below the header, on screen in a list that cannot scroll.
  public func beginEndFill() {
    guard var state = profile, materializer.order.isEmpty,
      rows.allSatisfy({ order($0.id) == nil || $0.id == Self.pinRowID })
    else { return }
    state.endFill = .running
    profile = state
  }

  /// The end row's load ended: the posts received before this still take its fill, in the next tick.
  public func endFillEnded() {
    guard profile?.endFill == .running else { return }
    profile?.endFill = .finishing(updates: pending.count)
  }

  /// Whether the posts of the list's `index`th pending update are the end row's fill (`beginEndFill()`).
  func fillsEnd(update index: Int) -> Bool {
    guard mutant != .profileEmptyLoadLate else { return false }
    switch profile?.endFill {
    case .running: return true
    case .finishing(let updates): return index < updates
    case nil: return false
    }
  }

  /// The end row's tap: the model fetches the next older page.
  func loadOlder() {
    guard let state = profile, state.shownEnd.isTappable else { return }
    changeProfile { $0.fruitless = 0 }
    state.actions?(.loadOlder)
  }

  /// What the reader comes near loads, once the tick's rows are laid out: a hole between shown posts, and older posts
  /// at the end. Older pages that bring nothing this list shows (an author who only replies, on "Posts") stop loading
  /// by themselves after `ProfileListState.fruitlessPages`, or one screen would read a whole history.
  func stepProfile() {
    tellNewestShown()
    guard let state = profile, state.shown, pendingRestore == nil else { return }
    for hole in state.holes where !state.askedHoles.contains(hole.upperBound) {
      let below = landingIndex(HomeRowKey(HomeGapKeys.key(hole.upperBound)), from: 0)
      guard below < rows.count, isNear(rows[below].id) else { continue }
      profile?.askedHoles.insert(hole.upperBound)
      state.actions?(.loadHole(hole))
    }
    loadNewer(state)
    guard state.end == .more else { return }
    if let before = state.rowsAtLoad {
      changeProfile {
        $0.rowsAtLoad = nil
        $0.fruitless = rows.count > before ? 0 : $0.fruitless + 1
      }
    }
    guard let state = profile, state.shownEnd == .loading, isNear(Self.gapRowID) else { return }
    changeProfile {
      $0.rowsAtLoad = rows.count
      $0.end = .loading
    }
    state.actions?(.loadOlder)
  }

  /// Whoever counts what is new hears when the newest post of a list without a header comes on screen, and leaves it: of
  /// a row that people can join the newest one drawn, not one it has still to show, and only while its top is on screen:
  /// who they are stands there, and the card below it can fill the screen.
  private func tellNewestShown() {
    guard let state = profile, state.row == nil else { return }
    var newest: HomeOrder?
    if let row = rows.first, case .post(let post) = row.content, let rowPlacement,
      let offset = rowPlacement.rulerOffset(of: row.id), rowPlacement.shows(row.id, atRulerOffset: offset),
      post.crowd == nil || offset >= -1
    {
      newest = post.order
    }
    guard newest != state.newestShown else { return }
    profile?.newestShown = newest
    state.actions?(.showsNewest(newest))
  }

  /// The header and end row work of this tick: whether it has any.
  func takeProfileWork(_ work: inout HomeTickWork) {
    guard var state = profile else { return }
    if case .finishing = state.endFill {
      state.endFill = nil
      profile = state
    }
    work.profileInsert = !state.shown
    let isHeld = growthHold?.holdsStructure() ?? false
    if !isHeld, fitRoom(&state) { profile = state }
    work.headerChanged = state.headerChanged && !(isHeld && state.row.map(resizesHeader) == true)
    work.endChanged = state.endChanged
    if let change = state.bioRequest, mutant == .bioIgnoresHold || !isHeld {
      work.bioChange = change
    }
  }

  /// Inserts the header and the end row (the first tick), applies the header's and the end row's changes and the bio.
  func applyProfile(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard var state = profile else { return }
    if work.profileInsert {
      let header = state.row.map { TimelineRowModel(id: ProfileListState.headerRowID, content: .profileHeader($0)) }
      let end = TimelineRowModel(id: Self.gapRowID, content: .end(state.shownEnd))
      if let header { rows.insert(header, at: 0) }
      rows.append(end)
      for model in [header, end].compactMap(\.self) {
        modelsByID[model.id] = model
        builder.inserted.append(model.id)
      }
      rebuildIndex()
      state.shown = true
      state.headerChanged = false
      state.endChanged = false
    }
    applyBio(work, &state, &builder)
    if state.headerChanged, work.headerChanged || work.bioChange != nil, let row = state.row,
      let model = modelsByID[ProfileListState.headerRowID]
    {
      if resizesHeader(row) { builder.heightChanges.updateValue(nil, forKey: ProfileListState.headerRowID) }
      model.resolve(.profileHeader(row))
      if mutant == .headerGrows { model.update { $0.extraHeight += 40 } }
      builder.updated.insert(ProfileListState.headerRowID)
      state.headerChanged = false
    }
    if state.endChanged, let model = modelsByID[Self.gapRowID] {
      model.resolve(.end(state.shownEnd))
      if mutant == .profileEndGrows { model.update { $0.extraHeight += 20 } }
      builder.updated.insert(Self.gapRowID)
      state.endChanged = false
    }
    profile = state
  }

  private func applyBio(_ work: HomeTickWork, _ state: inout ProfileListState, _ builder: inout HomeBatchBuilder) {
    guard let change = work.bioChange, var row = state.row else { return }
    let open = change == .open
    row.header.expanded = open
    row.openedBio = open ? row.header.bio : nil
    if !open { (row.room, state.roomAsked) = (ProfileRoom(for: row.header), false) }
    state.row = row
    state.bioRequest = nil
    state.headerChanged = true
    if mutant != .bioUndeclared { builder.heightChanges.updateValue(nil, forKey: ProfileListState.headerRowID) }
  }

  /// Whether `row` has another height than the header shown, apart from an opened bio: the user gave the person a name or
  /// took it back, or the header has the room for what came.
  private func resizesHeader(_ row: ProfileHeaderRow) -> Bool {
    guard case .profileHeader(let shown) = modelsByID[ProfileListState.headerRowID]?.content else { return false }
    return shown.header.hasPetname != row.header.hasPetname || shown.room != row.room
  }

  /// The header's jobs, when its row is in the resolvers' window: on screen (`visible`) or within a few screens.
  func headerJobs(in window: TimelineResolveWindow) -> (visible: [ResolveJob], ahead: [ResolveJob]) {
    guard let header = profile?.row?.header else { return ([], []) }
    let id = ProfileListState.headerRowID
    let jobs = header.resolveJobs(ready: pictureReady, loadable: Self.isLoadable)
    let again = header.profile?.nip05.flatMap { links?.addressToAskAgain(header.author, $0) }
    if window.visible.contains(id) { return (jobs + [again].compactMap(\.self), []) }
    if window.ahead.contains(id) { return ([], jobs.filter { !$0.checksAddress }) }
    return ([], [])
  }
}
