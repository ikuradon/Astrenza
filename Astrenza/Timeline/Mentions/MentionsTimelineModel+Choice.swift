import HomeTimeline
import NostrKit
import QuartzCore
import StoreCore
import TimelineSources

/// The user chooses what Mentions shows while it shows (docs/spec.md, "Mentions"). The relays are asked for all of it
/// whatever the choice, so only the list is made anew, from the store: the reader stays at the entry they are at, and what
/// the list left out before is as new as it was.
extension MentionsTimelineModel {
  func choose(_ new: MentionsChoice) {
    guard new != choice, source != nil else { return }
    choice = new
    marks.choice = new
    saveMarks()
    guard remaking == nil else { return }
    let run = runs
    remaking = Task {
      while !Task.isCancelled, listed != choice, await remake(as: choice) {}
      if runs == run { remaking = nil }
    }
  }

  /// False: the list stays as it is.
  private func remake(as choice: MentionsChoice) async -> Bool {
    guard let store, let shown = source, let seen = marks.seen else { return false }
    let (rules, receiver, kinds) = (session.mutes.rules, zapReceiver, choice.shown.kinds)
    let next = MentionsFeed(store: store, account: session.account, listing: kinds, mutes: rules, zaps: receiver)
    // What is new in it may begin further down.
    let since = min(floor, seen.oldest(of: kinds).createdAt)
    meanwhile = []
    guard let pages = await pages(of: next, since: since, reaching: shown) else {
      // A later run has its own.
      if source === shown { meanwhile = nil }
      return false
    }
    let wasLower = since < floor
    (listed, floor, shownFrom) = (choice, since, since)
    replace(shown, with: pages, of: next, mutes: rules)
    let missed = meanwhile ?? []
    meanwhile = nil
    for batch in missed { await show(batch) }
    // They may have changed during the reads.
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    if zapReceiver != receiver {
      await next.setZaps(zapReceiver)
      await readNewest(next)
    }
    await count()
    if wasLower { Task { await look(.recent) } }
    return true
  }

  /// The stored entries of the next list, down to below what is on the screen now. `nil`: the store cannot be read, or
  /// this run ended.
  private func pages(
    of next: MentionsFeed, since: Int64, reaching shown: HomeTimelineSource
  ) async -> [HomeStorePage]? {
    var pages: [HomeStorePage] = []
    while true {
      let below = pages.last?.events.last.map { TimelineCursor($0) }
      let page = try? await next.page(below: below, since: since)
      guard source === shown, !Task.isCancelled else { return nil }
      guard let page else {
        problem = Self.readProblem
        return nil
      }
      pages.append(page)
      guard page.cut, let last = page.events.last, let end = shown.screenEnd, last.createdAt >= end.createdAt else {
        return pages
      }
    }
  }

  /// In one step: no frame shows neither list.
  private func replace(
    _ shown: HomeTimelineSource, with pages: [HomeStorePage], of next: MentionsFeed, mutes rules: MuteRules
  ) {
    let list = makeList(pages[0], feed: next, mutes: rules)
    for page in pages.dropFirst() { list.receive(page.events, context: page.context, muted: page.muted) }
    list.takePlace(of: shown)
    list.resolverFeed = resolved
    (readingStored, parked, newestShown) = (false, [], nil)
    for page in pages { noteRead(page) }
    if moreStored, !olderRunning { list.setEnd(.more) }
    if looking != nil { list.beginEndFill() }
    (feed, source) = (next, list)
    shown.stop()
    list.tick(now: CACurrentMediaTime())
    if isOnScreen { list.start() }
  }
}
