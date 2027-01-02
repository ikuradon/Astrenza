import HomeTimeline
import NostrKit
import StoreCore
import TimelineSources

/// What the list shows of the store.
extension MentionsTimelineModel {
  /// A batch the store inserted: the entries down to where the list read, and with them whatever a shown row waits for.
  /// Those below come with the page that reads there.
  func show(_ batch: [Event]) async {
    guard let feed, let source else { return }
    if batch.contains(where: { $0.kind == 0 && $0.pubkey == session.account }) { askForZapKey() }
    let counts = batch.contains { $0.kind == 5 || source.materializer.waitsForCard($0) }
    guard let page = try? await feed.judged(batch) else {
      problem = Self.readProblem
      return
    }
    guard self.feed === feed else { return }
    if readingStored { parked += page.events.filter { !isRead($0) } }
    source.receive(page.events.filter(isRead), context: page.context, muted: page.muted)
    if counts || !page.events.isEmpty { await count() }
  }

  private func isRead(_ event: Event) -> Bool { !readDown.lists(before: TimelineCursor(event)) }

  func noteRead(_ page: HomeStorePage) {
    moreStored = page.cut
    readDown = page.cut ? page.events.last.map { TimelineCursor($0) } ?? readDown : .below(second: shownFrom)
  }

  /// The next stored entries, down to `shownFrom`, and how many came. `nil` when the store cannot be read.
  func readOn(_ feed: MentionsFeed) async -> Int? {
    readingStored = true
    let page = try? await feed.page(below: readDown, since: shownFrom)
    guard self.feed === feed else { return nil }
    readingStored = false
    let waiting = parked
    parked = []
    guard let page else {
      problem = Self.readProblem
      return nil
    }
    noteRead(page)
    source?.receive(page.events, context: page.context, muted: page.muted)
    let missed = waiting.filter(isRead)
    if !missed.isEmpty { await show(missed) }
    return page.events.count + missed.count
  }

  /// The newest stored entries again: a look's end may be heard before the batches it stored.
  func readNewest(_ feed: MentionsFeed) async {
    guard let page = try? await feed.page(below: nil, since: shownFrom), self.feed === feed else { return }
    source?.receive(page.events.filter(isRead), context: page.context, muted: page.muted)
  }

  /// All stored entries down to where the list has read: what counts now and did not before can stand anywhere among
  /// them, and no later read goes there again. They come late, like whatever lands between two shown entries.
  func readAgain(_ feed: MentionsFeed) async {
    var last: TimelineCursor?
    repeat {
      guard let page = try? await feed.page(below: last, since: shownFrom) else {
        problem = Self.readProblem
        return
      }
      guard self.feed === feed else { return }
      source?.receive(page.events.filter(isRead), context: page.context, muted: page.muted)
      last = page.cut ? page.events.last.map { TimelineCursor($0) } : nil
      // `readDown` is asked each time: the end of the list may load meanwhile.
    } while last?.lists(before: readDown) == true
  }
}
