import HomeTimeline
import NostrKit
import Observation
import StoreCore

/// The posts that quote a post (docs/spec.md, "The quotes of a post"), newest first, as their screen lists them.
@MainActor @Observable
public final class PostQuotesSource: PostRowsSource {
  public private(set) var quotes: [EventID] = []
  @ObservationIgnored private var places: [EventID: TimelineCursor] = [:]

  override var drawn: [EventID] { quotes }

  /// The place of the last quote listed.
  public var last: TimelineCursor? { quotes.last.flatMap { places[$0] } }

  /// The list goes on below `place`.
  public func reaches(below place: TimelineCursor) -> Bool { last.map(place.lists) ?? false }

  /// Lists the quotes of the page that are not listed yet, each at its place. `growsAtEnd`: the reader moved the list, so
  /// only those below the last one: one above would move the post being read, and comes with the next pull.
  public func take(_ page: HomeStorePage, growsAtEnd: Bool = false) {
    materializer.learn(page.muted.spam)
    let last = last
    let new = page.events.filter { event in
      guard places[event.id] == nil else { return false }
      guard growsAtEnd, let last else { return true }
      return last.lists(before: TimelineCursor(event))
    }
    // One at a time, in the order they show: of two that say the same, the upper one is whole.
    for post in new { _ = materializer.ingest([post], muted: page.muted.ids) }
    _ = materializer.ingest([], context: page.events + page.context, muted: page.muted.ids)
    for post in new where materializer.post(post.id) != nil {
      places[post.id] = TimelineCursor(post)
      quotes.append(post.id)
    }
    quotes.sort { lhs, rhs in
      guard let left = places[lhs], let right = places[rhs] else { return false }
      return left.lists(before: right)
    }
    windowChanged()
  }

  /// The list over again, for a pull: what a mute dimmed goes, and what is new comes in at its place.
  public func restart(with page: HomeStorePage) {
    (quotes, places) = ([], [:])
    startOver()
    take(page)
  }

  override func leaves(_ id: EventID) { quotes.removeAll { $0 == id } }

  /// The page was read under other mutes than those now: what it brought is judged again (`muteRequest`).
  public func isOutdated(_ page: HomeStorePage) -> Bool { page.muted.version != mutes.version }

  /// What of a batch the store inserted says something about a post that shows: a profile, a deletion, or a note that a
  /// card waits for.
  public func concerns(_ batch: [Event]) -> [Event] {
    guard !quotes.isEmpty else { return [] }
    return batch.filter { [0, 5].contains($0.kind) || materializer.waitsForCard($0.id) }
  }

  /// Those, with their context (`PostQuotesFeed.judged`).
  public func receive(_ page: HomeStorePage) {
    let update = materializer.ingest([], context: page.context, muted: page.muted.ids)
    if !update.resolved.isEmpty { windowChanged() }
  }
}
