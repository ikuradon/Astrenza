import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import StoreCore

/// What a search found, as its screen draws it: people, then the posts of this device, newest first, then what relays
/// found, in their order. A post is listed once, where it showed first. The lists only grow at their ends, until the
/// next search starts over.
@MainActor @Observable
public final class SearchSource: PostRowsSource {
  public private(set) var people: [SearchPerson] = []
  public private(set) var stored: [EventID] = []
  public private(set) var found: [EventID] = []
  /// Counts the people's pictures that became ready in the image cache, so their rows draw again.
  public private(set) var picturesReady = 0
  @ObservationIgnored private var peopleOnScreen: Set<PublicKey> = []
  /// Asked for once a search: the cache may give one up again.
  @ObservationIgnored private var delivered: Set<ResolveJob> = []

  override var drawn: [EventID] { stored + found }

  /// Another search: nothing of the one before stays.
  public func clear() {
    (people, stored, found) = ([], [], [])
    delivered = []
    startOver()
  }

  public func show(people: [SearchPerson]) {
    self.people = people
    windowChanged()
  }

  public func append(stored page: HomeStorePage) {
    stored += take(page)
  }

  /// What one relay found, after what the ones before it did.
  public func append(found page: HomeStorePage) {
    found += take(page)
  }

  /// The posts of the page not listed yet.
  private func take(_ page: HomeStorePage) -> [EventID] {
    _ = materializer.ingest(page.events, context: page.context, muted: page.muted.ids)
    var listed = Set(drawn)
    windowChanged()
    return page.events.map(\.id).filter { materializer.post($0) != nil && listed.insert($0).inserted }
  }

  /// The page was read under other mutes than those now: what it brought is judged again (`muteRequest`).
  public func isOutdated(_ page: HomeStorePage) -> Bool { page.muted.version != mutes.version }

  // MARK: The store

  /// What of a batch the store inserted says something about a post that shows: a profile, a deletion, or a note that a
  /// card waits for. New posts do not come into the results.
  public func concerns(_ batch: [Event]) -> [Event] {
    guard !drawn.isEmpty else { return [] }
    return batch.filter { [0, 5].contains($0.kind) || materializer.waitsForCard($0.id) }
  }

  /// Those, with their context (`SearchFeed.judged`).
  public func receive(_ page: HomeStorePage) {
    let update = materializer.ingest([], context: page.context, muted: page.muted.ids)
    if !update.resolved.isEmpty { windowChanged() }
  }

  /// What the rules now are asked about: every note that shows.
  public var muteRequest: HomeMuteRequest {
    HomeMuteRequest(rules: mutes, held: materializer.heldNotes, hidden: [], returnsMuted: false)
  }

  /// A post muted after it showed dims where it is.
  public func receive(_ answer: HomeMuteAnswer) {
    let before = materializer
    _ = materializer.judged(answer.muted, among: answer.judged) { before.post($0) }
  }

  // MARK: People

  public func appeared(_ person: PublicKey) {
    peopleOnScreen.insert(person)
    windowChanged()
  }

  public func disappeared(_ person: PublicKey) {
    peopleOnScreen.remove(person)
  }

  override var otherJobs: [ResolveJob] {
    pictures(of: people.filter { peopleOnScreen.contains($0.id) }).filter { job in
      guard case .image(let url, let use) = job, !delivered.contains(job) else { return false }
      return HomeTimelineSource.isLoadable(url) && !pictureReady(url, use)
    }
  }

  private func pictures(of people: [SearchPerson]) -> [ResolveJob] {
    people.flatMap { person in
      (person.profile.picture.map { [ResolveJob.image($0, .avatar)] } ?? [])
        + HomeEmojiText.used(in: person.profile.name ?? "", emoji: person.profile.emoji).map { .image($0.url, .emoji) }
    }
  }

  override public func receive(resolved results: [ResolveResult]) {
    let wanted = Set(pictures(of: people))
    for case .image(let url, let use) in results where wanted.contains(.image(url, use)) {
      delivered.insert(.image(url, use))
      picturesReady += 1
    }
    super.receive(resolved: results)
  }
}
