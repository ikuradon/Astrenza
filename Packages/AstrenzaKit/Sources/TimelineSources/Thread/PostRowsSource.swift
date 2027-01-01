import HomeTimeline
import NostrKit
import Observation
import ResolverCore

/// The posts of a post's detail, or of a list SwiftUI draws (a search): each with its profile, its cards and what the
/// resolvers brought (`HomeMaterializer`, the rules Home's rows have). It tells its own resolvers which rows are on
/// screen. What is listed, and in which order, is its subclass's to say.
@MainActor @Observable
public class PostRowsSource: NamesPeople {
  var materializer = HomeMaterializer(authors: nil, rowCap: .max)
  /// Whether the posts show what their content warning covers: asked now, and whenever the list starts over.
  @ObservationIgnored public var opensWarnings: @MainActor () -> Bool = { false } {
    didSet { materializer.opensWarnings = opensWarnings() }
  }
  /// The rules the next read is judged by.
  @ObservationIgnored public private(set) var mutes: MuteRules
  @ObservationIgnored private var petnames = Petnames.none
  @ObservationIgnored private let links: HomeLinkMemory?
  @ObservationIgnored let pictureReady: (String, ImageUse) -> Bool
  /// Where the rows' needs go; `nil`: rows show stored profiles only.
  @ObservationIgnored public var resolverFeed: (any HomeResolverFeed)? { didSet { windowChanged() } }
  @ObservationIgnored private var requests = HomeResolveWindow()
  @ObservationIgnored private var onScreen: Set<EventID> = []
  /// The rows near the screen, where the list knows them.
  @ObservationIgnored private var near: [EventID] = []
  @ObservationIgnored private var windowWaits = false
  /// The list glides, and nobody knows where to: no row is wanted.
  @ObservationIgnored private var glides = false

  /// `links`: the link pages and picture sizes the account's other lists learned (`HomeLinkMemory`).
  public init(
    links: HomeLinkMemory? = nil, mutes: MuteRules = .none,
    pictureReady: @escaping (String, ImageUse) -> Bool = { _, _ in false }
  ) {
    self.links = links
    self.mutes = mutes
    self.pictureReady = pictureReady
    startOver()
  }

  /// Forgets every post. A row the next list shows as well may never leave the screen, so what is on it stays noted.
  func startOver() {
    var fresh = HomeMaterializer(authors: nil, rowCap: .max)
    _ = fresh.mute(mutes.people)
    _ = fresh.name(petnames)
    fresh.opensWarnings = opensWarnings()
    prepare(&fresh)
    if let links { _ = fresh.apply(links.known) }
    materializer = fresh
  }

  /// How this list differs from Home's rows.
  func prepare(_ materializer: inout HomeMaterializer) {}

  /// The posts listed, in the order they are drawn.
  var drawn: [EventID] { [] }

  /// What else is on screen needs, after the posts.
  var otherJobs: [ResolveJob] { [] }

  /// The post as its row draws it; `nil` when its place shows none.
  public func post(_ id: EventID) -> HomePost? { materializer.post(id) }

  /// The mutes changed: the caller reads or judges again, and that dims what shows.
  public func setMutes(_ rules: MuteRules) {
    mutes = rules
    if !materializer.mute(rules.people).isEmpty { windowChanged() }
  }

  /// The names the user gave people, from now on.
  public func setPetnames(_ petnames: Petnames) {
    self.petnames = petnames
    if !materializer.name(petnames).isEmpty { windowChanged() }
  }

  /// What the rules now are asked about: every note that shows.
  public var muteRequest: HomeMuteRequest {
    HomeMuteRequest(rules: mutes, held: materializer.heldNotes, hidden: [], returnsMuted: false)
  }

  /// A post muted after it showed dims where it is.
  public func receive(_ answer: HomeMuteAnswer) {
    let before = materializer
    materializer.learn(answer.spam)
    _ = materializer.judged(answer.muted, among: answer.judged) { before.post($0) }
  }

  /// A pull to refresh, once everything was judged by the rules now: dimmed notes collapse or go, and those no longer
  /// muted show.
  public func settleMutes() {
    if !materializer.settleMutes().changed.isEmpty { windowChanged() }
  }

  // MARK: The store

  /// The page was read under other mutes than those now: what it brought is judged again (`muteRequest`).
  public func isOutdated(_ page: HomeStorePage) -> Bool { page.muted.version != mutes.version }

  /// What of a batch the store inserted says something about a post that shows: a profile, a deletion, or a note that a
  /// card waits for. A new post does not come in this way.
  public func concerns(_ batch: [Event]) -> [Event] {
    guard !drawn.isEmpty else { return [] }
    return batch.filter { [0, 5].contains($0.kind) || materializer.waitsForCard($0) }
  }

  /// Those, with their context, as the list's feed judged them.
  public func receive(_ page: HomeStorePage) {
    let update = materializer.ingest([], context: page.context, muted: page.muted.ids)
    if !update.resolved.isEmpty { windowChanged() }
  }

  // MARK: Rows

  /// A row's tap that changes the screen itself; a load goes to its resolvers.
  public func perform(_ action: TimelineRowAction) {
    switch action {
    case .load(let job): resolverFeed?.send(.tapped(job))
    case .revealPost(let id): revealed(materializer.revealPost(of: id))
    case .revealQuote(let id): revealed(materializer.revealQuote(of: id))
    case .hide(let note, let row): hide(note, in: row)
    case .expandBio, .showTab, .showPage, .showPeople, .conversation: break
    }
  }

  /// The user hid a post in this row: it is one line now, or it leaves the list.
  private func hide(_ note: EventID, in row: EventID) {
    let hidden = materializer.hid(note, in: row)
    for id in hidden.leaving {
      materializer.removalApplied(id)
      leaves(id)
    }
    windowChanged()
  }

  /// The row of `id` goes for good.
  func leaves(_ id: EventID) {}

  /// What a content warning covered shows now: its pictures may be needed.
  private func revealed(_ rows: [EventID]) {
    if !rows.isEmpty { windowChanged() }
  }

  public func appeared(_ id: EventID) {
    onScreen.insert(id)
    windowChanged()
  }

  public func disappeared(_ id: EventID) {
    onScreen.remove(id)
    windowChanged()
  }

  /// The rows on screen and near it, from a list that knows them all at once.
  func shows(_ ids: [EventID], near: [EventID]) {
    (onScreen, self.near) = (Set(ids), near)
    windowChanged()
  }

  // MARK: Resolvers

  /// While the list moves the resolvers take pictures and names only. `glides`: it moves by itself to a place that
  /// only UIKit's lists know, so nothing starts for what may fly past.
  public func moving(_ moves: Bool, glides: Bool = false) {
    resolverFeed?.send(.moving(moves))
    guard glides != self.glides else { return }
    self.glides = glides
    windowChanged()
  }

  /// Mobile data mode without a preview server: pictures wait for a tap in it.
  public func setMobileData(_ on: Bool) { setMobileData(on, picturesWait: on) }

  /// Mobile data mode changed, or whether pictures wait for a tap: the rows' jobs go out again, since the ones it held
  /// back were dropped.
  public func setMobileData(_ on: Bool, picturesWait: Bool) {
    links?.isOnMobileData = on
    resolverFeed?.send(.network(ResolveNetwork(mobileData: on, picturesWait: picturesWait)))
    windowChanged()
  }

  /// What the resolvers brought: an address's check, a picture, a link's page, or how a card's lookup ended.
  public func receive(resolved results: [ResolveResult]) {
    requests.received(results)
    links?.record(results)
    if !materializer.apply(results).isEmpty { windowChanged() }
  }

  /// The rows on screen changed, or what they need: their jobs go out once in this turn of the main actor, however many
  /// rows a scroll or a read changed.
  func windowChanged() {
    guard resolverFeed != nil, !windowWaits else { return }
    windowWaits = true
    Task {
      windowWaits = false
      sendWindow()
    }
  }

  private func sendWindow() {
    guard let resolverFeed else { return }
    guard !glides else { return resolverFeed.send(.window(visible: [], ahead: [])) }
    let posts = drawn.filter(onScreen.contains).compactMap(post)
    let ahead = near.compactMap(post)
    let jobs = requests.jobs(
      visible: posts, ahead: ahead, ready: pictureReady, loadable: HomeTimelineSource.isLoadable)
    let again = links?.jobsToAskAgain(for: posts) ?? []
    resolverFeed.send(
      .window(visible: jobs.visible + otherJobs + again, ahead: jobs.ahead),
      noteHints: HomeTimelineSource.noteHints(of: posts + ahead),
      unknownPictures: HomeResolveWindow.unknownPictures(of: posts + ahead, in: jobs))
  }
}
