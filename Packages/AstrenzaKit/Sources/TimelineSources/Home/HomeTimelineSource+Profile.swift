import HomeTimeline
import NostrKit
import ResolverCore
import TimelineRows

/// A profile list (decision 0002, "Profiles"): a bounded home source over one author (`TimelineUpdates.bounded`) on a
/// screen that counts no unread posts, with the profile's header as its first row and the end row as its last. Every
/// timeline rule holds unchanged; what differs:
/// - the header and the end row apply with the first tick; the header's resolves (its kind 0 and kind 3, the badge, its
///   pictures) and the end row's states are content-only;
/// - the bio's "more" and "less" are the header's one height change, declared and measured in the batch that applies
///   it (`heightChanges[header] = nil`), never during a momentum;
/// - a post newer than every shown post lands between the header and the first post, a boundary between two shown
///   rows, so it is a late insert (R11) instead of a top insert (the bounded rule), and nothing counts as new or unread
///   (the screen's);
/// - the posts of an older page land above the end row, and the batch names the end row as the gap row it fills, so
///   when the end row is the anchor the post above it stays.
extension HomeTimelineSource {
  /// A profile list of `header`'s author: its header first, its end row last, the replies left out unless `tab` lists
  /// them.
  public convenience init(
    profile header: ProfileHeader, tab: ProfileListTab, rowCap: Int = HomeMaterializer.defaultRowCap,
    mutant: HomeTimelineMutant? = nil, host: HomeSourceHost
  ) {
    self.init(
      materializer: HomeMaterializer(authors: [header.author], rowCap: rowCap, includesReplies: tab.includesReplies),
      updates: .bounded, screen: TimelineScreen(countsUnread: false),
      profile: ProfileListState(row: ProfileHeaderRow(header: header, tab: tab)), diagnosticsName: "profile",
      mutant: mutant, host: host)
  }

  /// The screen shows a header above the rows.
  var hasHeader: Bool { profile != nil }

  /// Applies `change` to the header; it shows in the next tick, as a content-only resolve.
  func updateHeader(_ change: (inout ProfileHeader) -> Bool) {
    guard var state = profile else { return }
    if change(&state.row.header) {
      state.headerChanged = true
      profile = state
    }
  }

  /// The bio opens or closes in the next tick that holds no structure (a tap ends a momentum).
  public func setBioOpen(_ open: Bool) {
    guard var state = profile, (state.row.openedBio != nil) != open || state.bioRequest != nil else { return }
    state.bioRequest = open ? .open : .close
    profile = state
  }

  /// The end row's state; it shows in the next tick.
  public func setEnd(_ end: ProfileEnd) {
    guard var state = profile, state.end != end, state.end != .capped else { return }
    state.end = end
    state.endChanged = true
    profile = state
  }

  /// The tab the header shows as selected.
  public func setTab(_ tab: ProfileListTab) {
    guard var state = profile, state.row.tab != tab else { return }
    state.row.tab = tab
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

  /// The profile's actions: the bio's "more" and "less" and the tab reach the model, which sets them on both lists.
  func performProfile(_ action: TimelineRowAction) {
    switch action {
    case .expandBio(let open): profile?.actions?(.expandBio(open))
    case .showTab(let tab): profile?.actions?(.showTab(tab))
    case .load, .revealPost, .revealQuote: break
    }
  }

  /// The end row's load begins on a list that shows no post (the profile's first load, scenario "first open"): until it
  /// ended (`endFillEnded()`), every post the list takes is its fill, wherever its order puts it, applied at once and
  /// held only during a momentum, and the batch names the end row as the row it fills, so the header stays when the end
  /// row is the anchor. Without it the first batch would append, and every later one, newer, would wait under R11
  /// below the header, on screen in a list that cannot scroll.
  public func beginEndFill() {
    guard var state = profile, rows.allSatisfy({ order($0.id) == nil }), materializer.order.isEmpty else { return }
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
    guard let state = profile, state.end.isTappable else { return }
    state.actions?(.loadOlder)
  }

  /// The header and end row work of this tick: whether it has any.
  func takeProfileWork(_ work: inout HomeTickWork) {
    guard var state = profile else { return }
    if case .finishing = state.endFill {
      state.endFill = nil
      profile = state
    }
    work.profileInsert = !state.shown
    work.headerChanged = state.headerChanged
    work.endChanged = state.endChanged
    if let change = state.bioRequest, mutant == .bioIgnoresHold || !(growthHold?.holdsStructure() ?? false) {
      work.bioChange = change
    }
  }

  /// Inserts the header and the end row (the first tick), applies the header's and the end row's changes and the bio.
  func applyProfile(_ work: HomeTickWork, _ builder: inout HomeBatchBuilder) {
    guard var state = profile else { return }
    if work.profileInsert {
      let header = TimelineRowModel(id: ProfileListState.headerRowID, content: .profileHeader(state.row))
      let end = TimelineRowModel(id: Self.gapRowID, content: .profileEnd(state.end))
      rows.insert(header, at: 0)
      rows.append(end)
      for model in [header, end] {
        modelsByID[model.id] = model
        builder.inserted.append(model.id)
      }
      rebuildIndex()
      state.shown = true
      state.headerChanged = false
      state.endChanged = false
    }
    if let change = work.bioChange {
      let open = change == .open
      state.row.header.expanded = open
      state.row.openedBio = open ? ProfileBio(text: state.row.header.about, emoji: state.row.header.aboutEmoji) : nil
      state.bioRequest = nil
      state.headerChanged = true
      if mutant != .bioUndeclared { builder.heightChanges.updateValue(nil, forKey: ProfileListState.headerRowID) }
    }
    if state.headerChanged, let model = modelsByID[ProfileListState.headerRowID] {
      model.resolve(.profileHeader(state.row))
      if mutant == .headerGrows { model.update { $0.extraHeight += 40 } }
      builder.updated.insert(ProfileListState.headerRowID)
      state.headerChanged = false
    }
    if state.endChanged, let model = modelsByID[Self.gapRowID] {
      model.resolve(.profileEnd(state.end))
      if mutant == .profileEndGrows { model.update { $0.extraHeight += 20 } }
      builder.updated.insert(Self.gapRowID)
      state.endChanged = false
    }
    profile = state
  }

  /// The window closed at the row cap: no older post shows any more.
  func profileCapped() {
    guard var state = profile, state.end != .capped else { return }
    state.end = .capped
    state.endChanged = true
    profile = state
  }

  /// The header's jobs, when its row is in the resolvers' window: on screen (`visible`) or within a few screens.
  func headerJobs(in window: TimelineResolveWindow) -> (visible: [ResolveJob], ahead: [ResolveJob]) {
    guard let header = profile?.row.header else { return ([], []) }
    let id = ProfileListState.headerRowID
    let jobs = { header.resolveJobs(ready: self.pictureReady, loadable: Self.isLoadable) }
    if window.visible.contains(id) { return (jobs(), []) }
    if window.ahead.contains(id) { return ([], jobs()) }
    return ([], [])
  }
}
