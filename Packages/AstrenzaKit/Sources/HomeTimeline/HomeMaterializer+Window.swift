import NostrKit

// MARK: Classification

extension HomeMaterializer {
  /// The window is closed: older posts are left out, below the gap row (the tail is unloaded).
  public var closed: Bool { shape.tail.state == .unloaded }

  /// The edges a post is classified against, taken before an ingest, removed posts included: a post is classified
  /// against them, not against posts of the same ingest, so a batch newer than every shown post is one top insert
  /// whatever its order.
  struct Bounds {
    /// The top stretch's live upper edge.
    let newest: HomeOrder?
    /// With a span: the top stretch's lower read cursor and the lower stretch's upper one.
    let spanAbove: HomeOrder?
    let spanBelow: HomeOrder?
    /// The edge the tail faces: the lowest stretch's oldest accepted post.
    let oldest: HomeOrder?
  }

  /// Where a post lands in the window.
  enum Placement {
    case top
    case late
    case span
    case tail
  }

  func classificationBounds() -> Bounds {
    let above = shape.split == nil ? nil : shape.top.lower
    let below = shape.split?.lower.upper
    #if DEBUG
      if boundsFollowDeletions {
        return Bounds(newest: order.first, spanAbove: above, spanBelow: below, oldest: order.last)
      }
    #endif
    // With every post read left out, a closed window still tells newer posts from those below it by its cursor.
    let newest = newestAccepted ?? (closed ? shape.top.lower : nil)
    return Bounds(newest: newest, spanAbove: above, spanBelow: below, oldest: tailEdge(below: below))
  }

  /// The oldest accepted post, which the tail faces; with a span, never above the lower stretch's upper cursor (a
  /// lower stretch with no accepted post faces the tail with that cursor). Not the lowest read cursor: a post between
  /// the oldest accepted post and a cursor past posts that show no row (deleted ones, a profile's replies) is appended
  /// at once, while classified by the cursor it would be a late insert, which waits under R11 while the end is shown.
  private func tailEdge(below: HomeOrder?) -> HomeOrder? {
    guard let below else { return oldestAccepted }
    guard let oldest = oldestAccepted, !(oldest < below) else { return below }
    return oldest
  }

  /// The span comes first: its read cursors bound it, not the accepted posts. When every post the top stretch read was
  /// deleted, the newest accepted post lies below the span, and a post stored in the span is newer than it; taken as a
  /// top insert, it would get a row while the span's count counts it too.
  func placement(of key: HomeOrder, _ bounds: Bounds) -> Placement {
    if let above = bounds.spanAbove, let below = bounds.spanBelow, above < key, key < below, !topClassifiedFirst {
      #if DEBUG
        if windowMutant == .spanPostsAsLateInserts { return .late }
      #endif
      return .span
    }
    if let newest = bounds.newest, key < newest { return .top }
    if let above = bounds.spanAbove, let below = bounds.spanBelow {
      if !(above < key) { return .late }
      if key < below {
        #if DEBUG
          if windowMutant == .spanPostsAsLateInserts { return .late }
        #endif
        return .span
      }
    }
    if let oldest = bounds.oldest, key < oldest { return .late }
    return .tail
  }

  /// The `topClassifiedFirst` mutant (`HomeWindowMutant`).
  private var topClassifiedFirst: Bool {
    #if DEBUG
      return windowMutant == .topClassifiedFirst
    #else
      return false
    #endif
  }

  /// A stored post the sync delivered: a top insert, a late insert, appended below an exhausted tail (until the row
  /// cap closes it), or no row: in the span, below an unloaded tail or below the append floor it is left to the read of
  /// that part, and parked while one runs. A muted one gets none either where they are left out (`taken`).
  mutating func accept(_ event: Event, bounds: Bounds, batch: [EventID: Event], _ update: inout HomeUpdate) {
    guard posts[event.id] == nil, !removed.contains(event.id), isListed(event),
      let post = HomePost(event: event, showsActivity: activityAccount != nil)
    else { return }
    if deletions[event.id]?.contains(event.pubkey) == true {
      removed.insert(event.id)
      return
    }
    let place = placement(of: post.order, bounds)
    switch place {
    case .top, .late:
      guard let post = taken(post) else { return }
      let id = admit(post, batch: batch)
      if case .top = place { update.top.append(id) } else { update.late.append(id) }
    case .span:
      update.spanTouched = true
      park(event, batch: batch, in: .span)
    case .tail: acceptBelow(event, post, batch: batch, &update)
    }
  }

  /// A post below the oldest accepted one (`accept`). It is left to the next read of the tail only when that read would
  /// find it: not above the read cursor, which can be far below the oldest post shown (the posts read last were muted or
  /// deleted), and not when it was read already and comes back from a mute.
  private mutating func acceptBelow(
    _ event: Event, _ post: HomePost, batch: [EventID: Event], _ update: inout HomeUpdate
  ) {
    let aboveCursor = shape.lowest.lower.map { !($0 < post.order) } ?? false
    let isRead = aboveCursor || hidden[event.id] != nil
    let belowFloor = shape.tail.appendFloor.map { post.createdAt < $0 } ?? false
    guard isRead || (!closed && !belowFloor) else {
      update.tailTouched = true
      park(event, batch: batch, in: .tail)
      return
    }
    guard let post = taken(post) else { return }
    guard isRead || order.count < rowCap else {
      shape.tail.state = .unloaded
      update.appendsGap = true
      update.tailTouched = true
      return
    }
    update.appended.append(admit(post, batch: batch))
    if shape.lowest.lower.map({ $0 < post.order }) ?? true { shape.setLowestLower(post.order) }
  }

  /// Takes `post` as accepted, with its author's known profile, the resolver results known for it and its cards.
  mutating func admit(_ post: HomePost, batch: [EventID: Event]) -> EventID {
    let key = post.order
    let whole = withOpenedCards(post, batch: batch)
    let post = withCard(withKnownResults(withKnownProfiles(opened(whole))), row: post.id, batch: batch)
    posts[post.id] = post
    order.insert(key, at: insertionIndex(key))
    if newestAccepted.map({ key < $0 }) ?? true { newestAccepted = key }
    if oldestAccepted.map({ $0 < key }) ?? true { oldestAccepted = key }
    return post.id
  }

  /// Parks a post of the part a read of it runs for, with the notes of its batch its cards and its reply line can show.
  private mutating func park(_ event: Event, batch: [EventID: Event], in part: HomeWindowPart) {
    guard var read = shape.read(of: part) else { return }
    var notes: [EventID: Event] = [:]
    func take(_ post: HomePost?) -> Event? {
      if let parent = post?.answered?.id { notes[parent] = batch[parent] }
      guard let card = post?.card?.name.id, let note = batch[card] else { return nil }
      notes[card] = note
      return note
    }
    if let note = take(HomePost(event: event)) { _ = take(HomePost(event: note)) }
    read.parked[event.id] = HomePartRead.Parked(event: event, notes: notes)
    shape.setRead(read, of: part)
  }

  /// The read cursor a read that returned `events` leaves at its far end: the oldest (`older`) or newest post among
  /// them, accepted or not.
  func readCursor(_ events: [Event], toward end: HomeLoadEnd) -> HomeOrder? {
    let posts = candidates(events).filter(movesCursor)
    let edge = end == .older ? posts.last : posts.first
    return edge.map { HomeOrder(createdAt: $0.createdAt, id: $0.id) }
  }

  private func movesCursor(_ event: Event) -> Bool {
    #if DEBUG
      if windowMutant == .cursorFollowsAccepted { return posts[event.id] != nil && !removed.contains(event.id) }
    #endif
    return true
  }
}

// MARK: Reads

extension HomeMaterializer {
  /// The window's first read with its span, on a materializer that holds nothing yet: the newest page is the top stretch and `read.around` the lower one, with
  /// the span between them while `read.spanTotal` counts posts there; without them, one stretch. Every post read is
  /// accepted, whatever the row cap (the cap bounds appends). Returns the rows in order, the gap row last when the tail
  /// is unloaded; the span has no `HomeRow`.
  @discardableResult
  public mutating func start(_ read: HomeWindowRead) -> [HomeRow] {
    var update = HomeUpdate()
    var resolved = Set<EventID>()
    take(read.muted.ids, on: read.newest + read.around + read.context)
    learn(read.muted.spam)
    let batch = applyContext(read.context + read.newest + read.around, &update, &resolved)
    let posts = candidates(read.newest + read.around)
    // The post being read first: of all that say the same, it is the one that stays whole.
    for event in posts.filter({ $0.id == read.reading }) + posts { load(event, batch: batch, &update) }
    let newestEdge = read.edges?.newest ?? readCursor(read.newest, toward: .older)
    let around = (
      read.edges?.upper ?? readCursor(read.around, toward: .newer),
      read.edges?.lowest ?? readCursor(read.around, toward: .older)
    )
    if read.spanTotal > 0, newestEdge != nil, let upper = around.0 {
      shape.top.lower = newestEdge
      shape.split = HomeWindowShape.Split(
        span: HomeWindowShape.Span(total: read.spanTotal), lower: HomeWindowShape.Stretch(upper: upper, lower: around.1)
      )
    } else {
      shape.top.lower = around.1 ?? newestEdge
    }
    shape.tail.state = read.tailUnloaded ? .unloaded : .exhausted
    return order.map { HomeRow.post($0.id) } + (closed ? [.gap] : [])
  }

  /// The span's stored posts counted again (a batch or a deletion touched it): a count of 0 merges the stretches, no
  /// stored post being left between them. Nothing changes while a read of the span runs: its own count, read after its
  /// page, decides. Returns true when the stretches merged.
  @discardableResult
  public mutating func spanCounted(_ total: Int) -> Bool {
    guard var split = shape.split, split.span.read == nil else { return false }
    guard total > 0 else {
      shape.top.lower = split.lower.lower
      shape.split = nil
      return true
    }
    split.span.total = total
    shape.split = split
    return false
  }

  /// The oldest second the list shows: a stored post below it gets no row until a read of the tail lowers the floor.
  /// `nil`, the default: no floor.
  public mutating func setAppendFloor(_ second: Int64?) {
    shape.tail.appendFloor = second
  }

  /// A read of `part` starts, loading `end` (a tail read loads its newer end): posts classified into the part park
  /// until it applies or fails. Returns false, starting nothing, when the part is not unloaded or a read of it runs.
  /// `floor`: the oldest second a tail read reads, the append floor once it applied. A floor below the one now makes
  /// the tail unloaded: nothing between them was read.
  public mutating func beginRead(of part: HomeWindowPart, end: HomeLoadEnd = .newer, floor: Int64? = nil) -> Bool {
    switch part {
    case .span: guard shape.span != nil else { return false }
    case .tail: guard tailUnread(downTo: floor) else { return false }
    }
    guard shape.read(of: part) == nil else { return false }
    shape.setRead(part == .tail ? HomePartRead(end: .newer, floor: floor) : HomePartRead(end: end), of: part)
    return true
  }

  /// Whether the store may hold posts below the lowest stretch, down to `floor`, that no read has loaded.
  public func tailUnread(downTo floor: Int64?) -> Bool {
    if closed { return true }
    guard let appendFloor = shape.tail.appendFloor else { return false }
    return floor.map { $0 < appendFloor } ?? false
  }

  /// The read of `part` failed: its parked posts are dropped (the store keeps them).
  public mutating func failRead(of part: HomeWindowPart) {
    shape.setRead(nil, of: part)
  }

  /// The read of `part` returned `page` (cut at the far edge of the part) with its `context`. `reachedEnd`: the page
  /// reached the far edge, so it covered the whole part. `remaining`: for a span, its stored posts counted after the
  /// page; 0 merges the stretches. Every post of the page and every parked post inside the range the read covered is
  /// loaded once, each parked one with the notes of its batch; the others are dropped (the store keeps them). The
  /// read's cursor moves past every post the page returned, accepted or not, and every parked post it loaded.
  /// `readTo`: the last post read, where the page leaves out posts a timeline's condition does not show.
  public mutating func applyRead(
    of part: HomeWindowPart, page: [Event], context: [Event] = [], reachedEnd: Bool, remaining: Int = 0,
    muted: Set<EventID>? = nil, readTo: HomeOrder? = nil
  ) -> HomeUpdate {
    var update = HomeUpdate()
    take(muted, on: page + context)
    guard let read = shape.read(of: part) else { return update }
    shape.setRead(nil, of: part)
    var resolved = Set<EventID>()
    var batch = applyContext(context + page, &update, &resolved)
    let toward: HomeLoadEnd = read.end == .newer ? .older : .newer
    let merges = part == .span && remaining <= 0
    let covers = coverage(
      of: part, read, edge: readTo ?? readCursor(page, toward: toward), whole: reachedEnd || merges)
    var events = candidates(page)
    let returned = Set(events.map(\.id))
    for parked in parkedPosts(read) where !returned.contains(parked.event.id) && covers(parked.event.order) {
      events.append(parked.event)
      batch.merge(parked.notes) { first, _ in first }
    }
    for event in candidates(events) { load(event, batch: batch, &update) }
    let edges = [readTo, readCursor(events, toward: toward)].compactMap(\.self)
    let edge = toward == .older ? edges.max() : edges.min()
    if part == .tail, let floor = read.floor { shape.tail.appendFloor = floor }
    move(part, end: read.end, edge: edge, remaining: remaining, reachedEnd: reachedEnd)
    finish(&update, resolved)
    return update
  }

  /// A post a read loaded: accepted wherever it lands, unless it is shown already, removed, a reply or a muted post the
  /// list leaves out, or deleted by its author.
  private mutating func load(_ event: Event, batch: [EventID: Event], _ update: inout HomeUpdate) {
    guard posts[event.id] == nil, !removed.contains(event.id), isListed(event),
      let post = HomePost(event: event, showsActivity: activityAccount != nil)
    else { return }
    guard deletions[event.id]?.contains(event.pubkey) != true else {
      removed.insert(event.id)
      return
    }
    if let post = taken(post) { update.loaded.append(admit(post, batch: batch)) }
  }

  /// Whether `read` of `part`, which returned posts up to `edge`, covered a post: inside the part, and up to the edge
  /// unless it covered the whole part (a tail read's ends at its floor).
  private func coverage(
    of part: HomeWindowPart, _ read: HomePartRead, edge: HomeOrder?, whole: Bool
  ) -> (HomeOrder) -> Bool {
    let reached: (HomeOrder) -> Bool = { key in
      whole || edge.map { read.end == .newer ? !($0 < key) : !(key < $0) } ?? false
    }
    switch part {
    case .tail:
      let from = shape.lowest.lower
      let floor = read.floor ?? .min
      return { key in (from.map { $0 < key } ?? true) && key.createdAt >= floor && reached(key) }
    case .span:
      guard let above = shape.top.lower, let below = shape.split?.lower.upper else { return { _ in false } }
      return { key in above < key && key < below && reached(key) }
    }
  }

  /// Moves the read's cursor to `edge`, the far end of what it loaded; a span counted empty merges the stretches.
  private mutating func move(
    _ part: HomeWindowPart, end: HomeLoadEnd, edge: HomeOrder?, remaining: Int, reachedEnd: Bool
  ) {
    switch part {
    case .tail:
      if let edge { shape.setLowestLower(edge) }
      shape.tail.state = reachedEnd ? .exhausted : .unloaded
    case .span:
      guard var split = shape.split else { return }
      guard remaining > 0 else {
        shape.top.lower = split.lower.lower
        shape.split = nil
        return
      }
      if let edge {
        if end == .newer { shape.top.lower = edge } else { split.lower.upper = edge }
      }
      split.span.total = remaining
      shape.split = split
    }
  }

  private func parkedPosts(_ read: HomePartRead) -> [HomePartRead.Parked] {
    #if DEBUG
      if windowMutant == .parkedDropped { return [] }
    #endif
    return read.parked.keys.sorted().compactMap { read.parked[$0] }
  }
}

extension Event {
  fileprivate var order: HomeOrder { HomeOrder(createdAt: createdAt, id: id) }
}
