import HomeTimeline
import NostrKit
import TimelineRows

// MARK: Apply
extension HomeTimelineSource {
  /// The shown row right above where post `id` lands (`nil`: above the first row).
  func rowAbove(_ id: EventID) -> TimelineRowID? {
    materializer.post(id).flatMap { rowAbove($0.order) }
  }

  /// The shown row right above where a row of `order` lands (`nil`: above the first row).
  func rowAbove(_ order: HomeOrder) -> TimelineRowID? {
    rowAbove(HomeRowKey(order))
  }

  /// The shown row right above where a row sorting at `key` lands (`nil`: above the first row).
  func rowAbove(_ key: HomeRowKey) -> TimelineRowID? {
    let index = landingIndex(key, from: 0)
    return index > 0 ? rows[index - 1].id : nil
  }

  /// The index where a post of `order` goes among the shown rows at or after `start`.
  func landingIndex(_ order: HomeOrder, from start: Int) -> Int {
    landingIndex(HomeRowKey(order), from: start)
  }

  /// The index where a row sorting at `order` goes among the shown rows at or after `start`: past every row before it
  /// (`HomeRowKey`: a post by its order, a gap row and the scan row by where they show). The row that closes the
  /// window is the last.
  func landingIndex(_ order: HomeRowKey, from start: Int) -> Int {
    var low = start
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      if let shown = sortKey(rows[middle].id), shown < order { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// Where a shown row sorts (`HomeRowKey`): a post by its order, a gap row and the scan row by where they show, a
  /// profile's header first; `nil` for the row that closes the window.
  func sortKey(_ id: TimelineRowID) -> HomeRowKey? {
    if id == ProfileListState.headerRowID { return HomeRowKey(ProfileListState.headerKey) }
    if let pinned = span.pinned[id] { return pinned }
    if id == Self.scanRowID { return scanKey }
    if let order = order(id) { return HomeRowKey(order) }
    guard case .homeGap(let gap) = modelsByID[id]?.content else { return nil }
    return gapKey(gap)
      ?? HomeRowKey(HomeGapKeys.key(gapSecond(gap.range.lowerBound)), rank: .gap, lowerBound: gap.range.lowerBound)
  }

  /// A row that several are in stands where the newest of them stands, also while a momentum holds back that it shows
  /// that one: the next post may land right below it.
  func order(_ id: TimelineRowID) -> HomeOrder? {
    guard case .post(let post) = modelsByID[id]?.content else { return nil }
    return materializer.place(ofRow: post.id) ?? post.order
  }

  /// Whether the account wrote the post a row shows.
  func wroteRow(_ id: TimelineRowID) -> Bool {
    guard let account, case .post(let post) = modelsByID[id]?.content else { return false }
    return post.author == account
  }

  /// Row `id` draws its post as it is now (`asDrawn`); `reshapes`: in the form its people take, else in the one it has.
  func resolve(_ id: EventID, reshapes: Bool = false, _ builder: inout HomeBatchBuilder) {
    let rowID = Self.rowID(id)
    guard let model = modelsByID[rowID], var post = materializer.post(id) else { return }
    if case .post(let shown) = model.content {
      post = asDrawn(post, over: shown, in: rowID, reshapes: reshapes)
      cardMutant(shown, post, model)
      let before = Self.layout(of: shown)
      let after = Self.layout(of: post)
      if undeclaredByMutant(before, after) {
        builder.undeclared.insert(rowID)
      } else if before != after {
        builder.heightChanges.updateValue(nil, forKey: rowID)
      }
    }
    model.resolve(.post(post))
    if mutant == .resolveGrowsRow { model.update { $0.extraHeight += host.nameLineHeight } }
    if mutant == .pictureGrowsRow, resolverState.pictureResolved.contains(id) { model.update { $0.extraHeight += 40 } }
    builder.updated.insert(rowID)
  }

  /// The growth mutants that leave a change of layout undeclared: one of the link card's, the media box's, a repost's
  /// or a quote card's.
  private func undeclaredByMutant(_ before: HomeRowLayout, _ after: HomeRowLayout) -> Bool {
    switch mutant {
    case .linkGrowthUndeclared: before.link != after.link
    case .mediaGrowthUndeclared: before.media != after.media
    case .repostGrowthUndeclared: before.repost != after.repost
    case .quoteGrowthUndeclared: before.quotes != after.quotes
    case .quoteRevealUndeclared: before.reveals(after)
    default: false
    }
  }

  /// The card mutant: a card that ends not found shrinks.
  private func cardMutant(_ shown: HomePost, _ post: HomePost, _ model: TimelineRowModel) {
    guard mutant == .notFoundCardShrinks, shown.card?.state != .notFound, post.card?.state == .notFound else { return }
    model.update { $0.extraHeight -= 40 }
  }

  func insertTop(_ ids: [EventID], _ builder: inout HomeBatchBuilder) {
    for post in ids.compactMap({ materializer.post($0) }) {
      insert(post, at: landingIndex(post.order, from: 0), &builder)
      unread.leftUnshown(post.id)
    }
  }

  /// Jump to newest (when `jumps`): the newest post at the top of the list, in this tick's batch, and every post read.
  func jumpNow(_ jumps: Bool) {
    guard jumps else { return }
    jumpRequested = false
    guard let first = rows.first(where: { order($0.id) != nil }), let newest = order(first.id) else { return }
    unread.jumped(to: newest)
    requestRestore(TimelineAnchor(rowID: first.id, offset: 0), holdsPosition: false)
  }

  func applyLate(_ change: HomeLateChange, _ builder: inout HomeBatchBuilder) {
    switch change {
    case .insert(let id, let after):
      guard let post = materializer.post(id), let start = lateStart(below: after) else { return }
      insert(post, at: lateLandingIndex(HomeRowKey(post.order), below: start), &builder)
      lateInsertedIDs.insert(Self.rowID(id))
    case .remove(let rowID):
      removeRow(rowID, &builder)
      if let id = EventID(hex: rowID.rawValue) { materializer.removalApplied(id) }
    case .insertGap(let lower, let after):
      guard let gap = visibleGaps()[lower], let start = lateStart(below: after), let key = gapKey(gap) else { return }
      insertGapRow(gap, at: lateLandingIndex(key, below: start), &builder)
    case .removeGap(let rowID):
      removeRow(rowID, &builder)
    case .reshape(let rowID), .quote(let rowID):
      if let id = EventID(hex: rowID.rawValue) { resolve(id, reshapes: change == .reshape(rowID), &builder) }
    }
  }

  /// The index right below the row a late insert waited under; `nil` when that row is gone, and the insert with it.
  private func lateStart(below row: TimelineRowID?) -> Int? {
    guard let row = changes.resolvedLateTarget(row) else { return 0 }
    guard let index = indexByID[row] else {
      _ = changes.lateDropped(nil, time: currentTime)
      return nil
    }
    return index + 1
  }

  /// Where a late insert that waited below the row ending at `start` lands: past the rows shown since below that row.
  /// When this batch left that row sorting at or below the insert's place (a scan fill that settled the rows its read
  /// pinned, or a row it removed whose waiting inserts moved below the row above), the insert lands where its order
  /// puts it among every row.
  func lateLandingIndex(_ key: HomeRowKey, below start: Int) -> Int {
    guard start > 0, let above = sortKey(rows[start - 1].id), !(above < key) else {
      return landingIndex(key, from: start)
    }
    return landingIndex(key, from: 0)
  }

  /// Removes a shown row; late inserts below it move below the row above it.
  func removeRow(_ rowID: TimelineRowID, _ builder: inout HomeBatchBuilder) {
    guard let index = indexByID[rowID] else { return }
    changes.retargetLateInserts(below: rowID, to: index > 0 ? rows[index - 1].id : nil)
    rows.remove(at: index)
    modelsByID[rowID] = nil
    span.pinned[rowID] = nil
    builder.removed.append(rowID)
    rebuildIndex()
  }

  func insertGapRow(_ gap: HomeGap, at index: Int, _ builder: inout HomeBatchBuilder) {
    let model = TimelineRowModel(id: gapRowID(lowerBound: gap.range.lowerBound), content: .homeGap(gap))
    guard modelsByID[model.id] == nil else { return }
    rows.insert(model, at: index)
    modelsByID[model.id] = model
    builder.inserted.append(model.id)
    rebuildIndex()
  }

  /// The posts a gap load brings, where their order puts them: above the gap row, below the post read above it. The
  /// `fillBelowGap` mutant puts them right below the gap row instead.
  func insertFill(_ ids: [EventID], gap: TimelineRowID?, _ builder: inout HomeBatchBuilder) {
    for post in ids.compactMap({ materializer.post($0) }) {
      if mutant == .fillBelowGap, let gap, let index = indexByID[gap] {
        insert(post, at: index + 1, &builder)
      } else {
        insert(post, at: landingIndex(post.order, from: 0), &builder)
      }
    }
  }

  /// Older posts, below the last post, and what the list ends with. The index is built once after them: a page each
  /// time the reader nears the end of a list that only grows would otherwise walk every row for every post.
  func append(_ ids: [EventID], gap: Bool, _ builder: inout HomeBatchBuilder) {
    if !ids.isEmpty, updates == .bounded || end != nil { builder.belowAppended = rowsBelowLastPost() }
    for post in ids.compactMap({ materializer.post($0) }) {
      let model = TimelineRowModel(id: Self.rowID(post.id), content: .post(post))
      guard modelsByID[model.id] == nil else { continue }
      rows.insert(model, at: landingIndex(post.order, from: 0))
      modelsByID[model.id] = model
      builder.inserted.append(model.id)
    }
    if !ids.isEmpty { rebuildIndex() }
    if gap, end == nil, modelsByID[Self.gapRowID] == nil {
      let model = TimelineRowModel(id: Self.gapRowID, content: .gap)
      rows.append(model)
      modelsByID[model.id] = model
      builder.inserted.append(model.id)
      rebuildIndex()
    }
    applyEndRow(&builder)
  }

  func insert(_ post: HomePost, at index: Int, _ builder: inout HomeBatchBuilder) {
    let model = TimelineRowModel(id: Self.rowID(post.id), content: .post(post))
    guard modelsByID[model.id] == nil else { return }
    rows.insert(model, at: index)
    modelsByID[model.id] = model
    builder.inserted.append(model.id)
    rebuildIndex()
  }

  func rebuildIndex() {
    indexByID.removeAll(keepingCapacity: true)
    for (index, model) in rows.enumerated() { indexByID[model.id] = index }
  }
}

struct HomeBatchBuilder {
  var inserted: [TimelineRowID] = []
  var removed: [TimelineRowID] = []
  var updated: Set<TimelineRowID> = []
  /// A profile's bio opened or closed, or a resolve changed a row's layout (`HomeRowLayout`): measured in this batch
  /// (`nil`).
  var heightChanges: [TimelineRowID: Double?] = [:]
  /// The rows an older page landed above: the gap rows at the end of what was loaded, and the end row.
  var belowAppended: [TimelineRowID] = []
  /// Rows whose change of layout a growth mutant left undeclared.
  var undeclared: Set<TimelineRowID> = []
}

extension HomeTimelineSource {
  /// The tick's batch: its rows and changes, the rows it fills, the end a scan fill loaded for the scan row and the gap
  /// rows it moved, the gap rows whose older-end loads it applies, and the live tap token whose fill it applies alone. The `gapOlderKeepsAbove` mutant names no end for
  /// those gap rows, so the list keeps the row above one it would keep.
  func applyBatch(_ work: HomeTickWork, _ builder: HomeBatchBuilder, now: Double) -> TimelineApplyBatch {
    var batch = TimelineApplyBatch(
      time: now, rowIDs: rows.map(\.id), insertedIDs: builder.inserted, removedIDs: builder.removed,
      updatedIDs: builder.updated, heightChanges: builder.heightChanges)
    batch.filledGaps = work.filledGaps
    if let end = work.scanFill {
      for id in [Self.scanRowID] + work.movedGapIDs + work.exposedGapIDs { batch.filledEnds[id] = end }
    }
    for id in work.olderGaps where mutant != .gapOlderKeepsAbove { batch.filledEnds[id] = .older }
    let spent = spendTokens(work.tokens)
    if let label = tapTokens.label {
      tapTokens.label = nil
      (batch.tapToken, batch.tapTokenRow) = (label.token, label.row)
    } else {
      batch.sharedTapToken = spent
    }
    // An older page lands above the rows below the last post: when one of them is the row the list keeps, the post
    // above it stays instead.
    batch.filledGaps += builder.belowAppended.filter { !batch.filledGaps.contains($0) }
    return batch
  }
}
