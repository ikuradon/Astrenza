import HomeTimeline
import NostrKit
import Observation

/// The posts the account bookmarked or reacted to (docs/spec.md, "Profile"), the last collected first, as their page
/// lists them. Their names are known at once, the posts step by step: most of an old list is not on this device, and
/// nothing may move what is being read when it comes. So a step is listed below the ones before it, and what comes later
/// than that waits for a pull, unless the reader has not moved the list yet.
@MainActor @Observable
public final class CollectedPostsSource: PostRowsSource {
  public private(set) var posts: [EventID] = []
  /// How many of those looked at have no row: no relay had them, or they are of a kind the app does not draw.
  public private(set) var notShown = 0
  /// The list has a part besides that only the account can read.
  public private(set) var hidesSome = false
  /// The reader moved the list since it began.
  @ObservationIgnored public var isMoved = false

  @ObservationIgnored private var names: [CollectedPost] = []
  /// The place of each in `names`.
  @ObservationIgnored private var places: [PostName: Int] = [:]
  /// Those whose step is over, and among them those without a row.
  @ObservationIgnored private var over: Set<PostName> = []
  @ObservationIgnored private var lacking: Set<PostName> = []
  @ObservationIgnored private var listed: [EventID: PostName] = [:]

  override var drawn: [EventID] { posts }

  override func prepare(_ materializer: inout HomeMaterializer) { materializer.takesEveryPost = true }

  /// What is collected now. A post taken back keeps its row until the next pull: a slip can be put right there.
  public func take(_ collected: [CollectedPost], hidesSome: Bool) {
    names = collected
    places = Dictionary(collected.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { first, _ in first })
    if self.hidesSome != hidesSome { self.hidesSome = hidesSome }
  }

  /// The next step: the first `count` posts that were not looked at, as far down as the relays were asked (`floor`).
  /// Those that came in above what is listed are only among them while the list was not moved.
  public func next(_ count: Int, from floor: Int64? = nil) -> [CollectedPost] {
    let asked = names.prefix { post in post.time.map { $0 >= floor ?? .min } ?? true }
    let start = isMoved ? asked.lastIndex { over.contains($0.name) }.map { $0 + 1 } ?? 0 : 0
    return Array(asked[start...].lazy.filter { !self.over.contains($0.name) }.prefix(count))
  }

  /// The first `count` posts that came in above what is listed, while the reader has not moved the list.
  public func news(_ count: Int) -> [CollectedPost] {
    guard !isMoved, let last = names.lastIndex(where: { over.contains($0.name) }) else { return [] }
    return Array(names[..<last].lazy.filter { !self.over.contains($0.name) }.prefix(count))
  }

  /// What the store has of a step. `isOver`: nobody looks for the rest of it any longer. It may come all the same, and
  /// then the step is taken once more.
  public func take(_ read: CollectedPage, of step: [CollectedPost], isOver: Bool = true) {
    let (page, missing) = (read.page, Set(read.missing))
    materializer.learn(page.muted.spam)
    var events: [PostName: Event] = [:]
    for event in page.events { (events[.id(event.id)], events[event.lastingName]) = (event, event) }
    // One at a time, in the order they show: of two that say the same, the upper one is whole.
    let found = step.compactMap { post in events[post.name].map { (post.name, $0) } }
    for (_, event) in found where listed[event.id] == nil { _ = materializer.ingest([event], muted: page.muted.ids) }
    _ = materializer.ingest([], context: page.events + page.context, muted: page.muted.ids)
    for (name, event) in found where listed[event.id] == nil { list(event.id, as: name) }

    for post in step {
      let hasNoRow = missing.contains(post.name) || events[post.name].map { materializer.post($0.id) == nil } == true
      if isOver || !missing.contains(post.name) { over.insert(post.name) }
      if hasNoRow, over.contains(post.name) { lacking.insert(post.name) } else { lacking.remove(post.name) }
    }
    if notShown != lacking.count { notShown = lacking.count }
    windowChanged()
  }

  /// At its place, which is below the others for a step the reader scrolled to.
  private func list(_ post: EventID, as name: PostName) {
    guard materializer.post(post) != nil, let place = places[name] else { return }
    let below = posts.firstIndex { id in listed[id].flatMap { places[$0] }.map { $0 > place } ?? false }
    guard !isMoved || below == nil else { return }
    listed[post] = name
    posts.insert(post, at: below ?? posts.endIndex)
  }

  /// The list over again, for a pull: what was taken back goes, and what is new comes in at its place. `step` is its
  /// first one.
  public func restart(with read: CollectedPage, of step: [CollectedPost]) {
    (posts, listed, over, lacking, isMoved) = ([], [:], [], [], false)
    startOver()
    take(read, of: step, isOver: false)
  }

  /// The first step of the list once it starts over.
  public func first(_ count: Int) -> [CollectedPost] { Array(names.prefix(count)) }

  override func leaves(_ id: EventID) { posts.removeAll { $0 == id } }
}
