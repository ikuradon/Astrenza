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
    let index = landingIndex(order, from: 0)
    return index > 0 ? rows[index - 1].id : nil
  }

  /// The index where a row of `order` goes among the shown rows at or after `start`: past every row before it (a post
  /// by its order, a gap row by its key, `HomeGapKeys`). The row that closes the window is the last.
  func landingIndex(_ order: HomeOrder, from start: Int) -> Int {
    var low = start
    var high = rows.count
    while low < high {
      let middle = (low + high) / 2
      if let shown = sortKey(rows[middle].id), shown < order { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// Where a shown row sorts: a post by its order, a gap row by its key, a profile's header first; `nil` for the row
  /// that closes the window.
  func sortKey(_ id: TimelineRowID) -> HomeOrder? {
    if id == ProfileListState.headerRowID { return ProfileListState.headerKey }
    return order(id) ?? HomeGap.lowerBound(of: id).map(HomeGapKeys.key)
  }

  func order(_ id: TimelineRowID) -> HomeOrder? {
    guard case .post(let post) = modelsByID[id]?.content else { return nil }
    return post.order
  }

  func resolve(_ id: EventID, _ builder: inout HomeBatchBuilder) {
    let rowID = Self.rowID(id)
    guard let model = modelsByID[rowID], let post = materializer.post(id) else { return }
    if mutant == .repostCardGrows, case .post(let shown) = model.content, case .repost(_, _, nil) = shown.body,
      case .repost(_, _, .some) = post.body
    {
      model.update { $0.extraHeight += 40 }
    }
    if case .post(let shown) = model.content {
      cardMutant(shown, post, model)
      let before = Self.layout(of: shown)
      let after = Self.layout(of: post)
      if before != after, !undeclaredByMutant(before, after) {
        builder.heightChanges.updateValue(nil, forKey: rowID)
      }
    }
    model.resolve(.post(post))
    if mutant == .resolveGrowsRow { model.update { $0.extraHeight += host.nameLineHeight } }
    if mutant == .pictureGrowsRow, resolverState.pictureResolved.contains(id) { model.update { $0.extraHeight += 40 } }
    builder.updated.insert(rowID)
  }

  /// The growth mutants that leave a change of layout undeclared: one of the link card's, the media box's or a
  /// repost's.
  private func undeclaredByMutant(_ before: HomeRowLayout, _ after: HomeRowLayout) -> Bool {
    switch mutant {
    case .linkGrowthUndeclared: before.link != after.link
    case .mediaGrowthUndeclared: before.media != after.media
    case .repostCardGrows: before.repost != after.repost
    default: false
    }
  }

  /// The card mutants: a quote's card that gets its note grows, a card that ends not found shrinks.
  private func cardMutant(_ shown: HomePost, _ post: HomePost, _ model: TimelineRowModel) {
    switch mutant {
    case .quoteCardGrows where post.quote != nil && shown.card?.note == nil && post.card?.note != nil:
      model.update { $0.extraHeight += 40 }
    case .notFoundCardShrinks where shown.card?.state != .notFound && post.card?.state == .notFound:
      model.update { $0.extraHeight -= 40 }
    default:
      break
    }
  }

  func insertTop(_ ids: [EventID], _ builder: inout HomeBatchBuilder) {
    let posts = ids.compactMap { materializer.post($0) }
    guard !posts.isEmpty else { return }
    for post in posts {
      insert(post, at: landingIndex(post.order, from: 0), &builder)
      unread.leftUnshown(post.id)
    }
    let new = posts.filter { unread.arrived.contains($0.id) }
    if !new.isEmpty {
      changes.noteNewPostAuthors(new.sorted { $0.order < $1.order }.map { .publicKey($0.author) })
    }
  }

  /// Jump to newest (when `jumps`): the newest post at the top of the list, in this tick's batch, and every post read.
  func jumpNow(_ jumps: Bool) {
    guard jumps else { return }
    jumpRequested = false
    guard let first = rows.first(where: { order($0.id) != nil }), let newest = order(first.id) else { return }
    unread.setMarker(newest)
    requestRestore(TimelineAnchor(rowID: first.id, offset: 0), holdsPosition: false)
  }

  func applyLate(_ change: HomeLateChange, _ builder: inout HomeBatchBuilder) {
    switch change {
    case .insert(let id, let after):
      guard let post = materializer.post(id) else { return }
      let target = changes.resolvedLateTarget(after)
      guard let start = target.map({ indexByID[$0].map { $0 + 1 } }) ?? 0 else {
        _ = changes.lateDropped(nil, time: currentTime)
        return
      }
      insert(post, at: landingIndex(post.order, from: start), &builder)
      lateInsertedIDs.insert(Self.rowID(id))
    case .remove(let rowID):
      removeRow(rowID, &builder)
      if let id = EventID(hex: rowID.rawValue) { materializer.removalApplied(id) }
    case .insertGap(let lower, let after):
      guard let gap = visibleGaps()[lower] else { return }
      let target = changes.resolvedLateTarget(after)
      guard let start = target.map({ indexByID[$0].map { $0 + 1 } }) ?? 0 else {
        _ = changes.lateDropped(nil, time: currentTime)
        return
      }
      insertGapRow(gap, at: landingIndex(HomeGapKeys.key(lower), from: start), &builder)
      removePostsOfGap(gap, &builder)
    case .removeGap(let rowID):
      removeRow(rowID, &builder)
    }
  }

  /// Removes a shown row; late inserts below it move below the row above it.
  func removeRow(_ rowID: TimelineRowID, _ builder: inout HomeBatchBuilder) {
    guard let index = indexByID[rowID] else { return }
    changes.retargetLateInserts(below: rowID, to: index > 0 ? rows[index - 1].id : nil)
    rows.remove(at: index)
    modelsByID[rowID] = nil
    builder.removed.append(rowID)
    rebuildIndex()
  }

  func insertGapRow(_ gap: HomeGap, at index: Int, _ builder: inout HomeBatchBuilder) {
    let model = TimelineRowModel(id: HomeGap.rowID(lowerBound: gap.range.lowerBound), content: .homeGap(gap))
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

  func append(_ ids: [EventID], gap: Bool, _ builder: inout HomeBatchBuilder) {
    for post in ids.compactMap({ materializer.post($0) }) {
      insert(post, at: landingIndex(post.order, from: 0), &builder)
    }
    if gap, updates == .bounded { profileCapped() }
    if gap, modelsByID[Self.gapRowID] == nil {
      let model = TimelineRowModel(id: Self.gapRowID, content: .gap)
      rows.append(model)
      modelsByID[model.id] = model
      builder.inserted.append(model.id)
      rebuildIndex()
    }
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
}
