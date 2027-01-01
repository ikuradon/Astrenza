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

  /// Somebody found by a name that was taken back, and of whom nothing is stored, goes.
  override public func setPetnames(_ petnames: Petnames) {
    super.setPetnames(petnames)
    let named = people.compactMap { person in
      petnames.profile(person.profile, of: person.id).map {
        SearchPerson(id: person.id, profile: $0, isFollowed: person.isFollowed)
      }
    }
    if named != people { people = named }
  }

  public func append(stored page: HomeStorePage) {
    stored += take(page)
  }

  override func leaves(_ id: EventID) {
    stored.removeAll { $0 == id }
    found.removeAll { $0 == id }
  }

  /// What one relay found, after what the ones before it did.
  public func append(found page: HomeStorePage) {
    found += take(page)
  }

  /// The posts of the page not listed yet. The list takes them one at a time, in the order they show: of two that say the
  /// same, the upper one is whole. What they need comes last, and fills them.
  private func take(_ page: HomeStorePage) -> [EventID] {
    materializer.learn(page.muted.spam)
    for post in page.events { _ = materializer.ingest([post], muted: page.muted.ids) }
    _ = materializer.ingest([], context: page.events + page.context, muted: page.muted.ids)
    var listed = Set(drawn)
    windowChanged()
    return page.events.map(\.id).filter { materializer.post($0) != nil && listed.insert($0).inserted }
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
        + HomeEmojiText.pictures(in: person.profile.name ?? "", emoji: person.profile.emoji).map {
          .image($0.url, $0.use)
        }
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
