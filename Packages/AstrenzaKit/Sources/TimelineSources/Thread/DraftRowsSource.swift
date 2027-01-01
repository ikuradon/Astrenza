import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import StoreCore

/// The posts that are being written, as the rows a list will have of them (docs/spec.md, "The composer"). They are in no
/// store: they are handed in, with what the device has for showing them, and nothing that is missing is looked for.
@MainActor @Observable
public final class DraftRowsSource: PostRowsSource {
  /// In the order of their thread.
  public private(set) var drafts: [EventID] = []
  @ObservationIgnored private var known: [PublicKey: HomeProfile] = [:]
  @ObservationIgnored private var names = Petnames.none

  override var drawn: [EventID] { drafts }

  /// What `store` has for drawing these posts: the quoted and answered ones, and who wrote or is named in any of them.
  nonisolated public static func context(for events: [Event], in store: any EventStore) throws -> [Event] {
    try HomeStoreReads.context(for: events, in: store) { _ in false }
  }

  /// `known`: of people whose profile may not be among `context`.
  public func take(_ events: [Event], context: [Event], known: [PublicKey: HomeProfile]) {
    self.known = known
    _ = materializer.ingest(events, context: context)
    drafts = events.map(\.id)
    // No page is read for a post that is not out, and without its answer the card would wait for one. Said to these rows
    // alone: what a list learns of a page (`receive(resolved:)`) the others take over.
    for link in Set(drafts.compactMap { materializer.post($0)?.link }) {
      _ = materializer.apply([.preview(link, nil)])
    }
    windowChanged()
  }

  public override func setPetnames(_ petnames: Petnames) {
    names = petnames
    super.setPetnames(petnames)
  }

  /// Nobody asks a relay for the profile of somebody in it, so none is on its way: who has none here has their planet at
  /// once.
  public override func post(_ id: EventID) -> HomePost? {
    guard var post = super.post(id) else { return nil }
    post.profile = profile(post.profile, of: post.author)
    if let answered = post.answered, let author = answered.author {
      post.answered?.profile = profile(answered.profile, of: author)
    }
    if let quoted = post.card?.post {
      post.card?.post?.profile = profile(quoted.profile, of: quoted.author)
    }
    return post
  }

  private func profile(_ shown: HomeProfile?, of person: PublicKey) -> HomeProfile? {
    if let shown, shown.isStored { return shown }
    let stored = known[person].flatMap { $0.isStored ? $0 : nil }
    return names.profile(stored ?? HomeProfile(name: nil, picture: nil), of: person)
  }
}
