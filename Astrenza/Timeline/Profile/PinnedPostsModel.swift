import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import SyncCore
import TimelineSources

/// The other pinned posts of a profile, on a screen pushed over it: the stored ones. The profile asked for what is
/// missing, and goes on doing so below; what comes is read from the store.
@MainActor @Observable
final class PinnedPostsModel {
  let author: PublicKey
  let source: PinnedPostsSource
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  @ObservationIgnored private var feed: ProfileFeed?
  @ObservationIgnored private var pins = ProfilePins.none

  init(session: AccountSession, author: PublicKey) {
    (self.session, self.author) = (session, author)
    source = PinnedPostsSource(links: session.links, mutes: session.mutes.rules) {
      ResolverDisplay.shared.image($0, $1) != nil
    }
    source.opensWarnings = { AppPreferences.shared.opensWarnings }
    session.writer.petnames.follow(source, knowing: author)
  }

  func run() async {
    let inputs: ProfileTimelineInputs
    do {
      guard let read = try await session.profileInputs() else { return }
      inputs = read
    } catch {
      problem = ProfileTimelineModel.readProblem
      return
    }
    let rules = session.mutes.rules
    source.setMutes(rules)
    let feed = ProfileFeed(store: inputs.store, subject: .author(author), mutes: rules)
    self.feed = feed
    await read(from: feed)
    let first = await HomeTimelineModel.firstState(inputs.sync)
    guard !Task.isCancelled else { return }
    if session.mutes.rules.version > rules.version { setMutes(session.mutes.rules) }
    let resolvers = source.connect(inputs.resolvers, network: first.resolveNetwork)
    let mode = Task { await self.follow(inputs.sync, network: first.resolveNetwork) }
    defer {
      mode.cancel()
      resolvers?.end()
    }
    for await batch in inputs.events where concerns(batch) { await read(from: feed) }
  }

  private func read(from feed: ProfileFeed) async {
    do {
      let pins = try await feed.pins()
      guard self.feed === feed else { return }
      self.pins = pins
      source.take(pins)
      problem = nil
    } catch {
      problem = ProfileTimelineModel.readProblem
    }
  }

  /// The person's posts, list or deletions, somebody else's pinned post that came or went, somebody's profile, or a note
  /// a card waits for.
  private func concerns(_ batch: [Event]) -> Bool {
    pins.concerns(batch) || batch.contains { $0.pubkey == author || $0.kind == 0 || source.waitsForCard($0) }
  }

  private func follow(_ sync: any AccountSync, network: ResolveNetwork) async {
    var before = network
    for await state in await sync.states() where state.resolveNetwork != before {
      before = state.resolveNetwork
      source.setMobileData(before.mobileData, picturesWait: before.picturesWait)
    }
  }

  /// The account's mutes changed: what shows dims where it is.
  func setMutes(_ rules: MuteRules) {
    source.setMutes(rules)
    guard let feed else { return }
    let request = source.muteRequest
    Task { if let answer = try? await feed.judge(request) { source.receive(answer) } }
  }
}
