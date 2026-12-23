import NostrKit
import ZapCore

/// How the mutes show in a post's row (docs/spec.md, "Mutes"). A list that leaves muted posts out has no row for them,
/// except the ones muted after they showed.
public enum HomeMute: Hashable, Sendable {
  case none
  /// Muted after it showed: the row dims at the height it has, until the next pull to refresh.
  case dimmed
  /// One line of a fixed height in place of the post, until a tap (a conversation, a muted person's own profile).
  case collapsed
  /// Collapsed, then tapped: the row draws the post from now on in this list.
  case revealed
}

/// The muted ones among some events, as one set of rules judged them.
public struct HomeMuteVerdict: Hashable, Sendable {
  public static let none = HomeMuteVerdict(ids: [], version: 0)

  public let ids: Set<EventID>
  /// The rules' (`MuteRules.version`): a source that has newer ones judges again.
  public let version: Int

  public init(ids: Set<EventID>, version: Int) {
    self.ids = ids
    self.version = version
  }
}

/// A post read and left out for a mute.
public struct HomeHiddenPost: Hashable, Sendable {
  public let order: HomeOrder
  public let author: PublicKey

  init(_ post: HomePost) { (order, author) = (post.order, post.author) }
}

extension MuteRules {
  public func verdict(on events: [Event]) -> HomeMuteVerdict {
    HomeMuteVerdict(ids: muted(among: events), version: version)
  }

  /// `muted(amongMentions:)`.
  public func verdict(onMentions events: [Event]) -> HomeMuteVerdict {
    HomeMuteVerdict(ids: muted(amongMentions: events), version: version)
  }
}

/// The mutes in the materializer. It judges nothing: the caller hands it verdicts beside the events, and it looks ids
/// up. A post is muted when it or the post it reposts is, a quote card when its note is.
///
/// Two times: a new verdict changes only what a row draws at the height it has (`judged`), and a pull to refresh brings
/// the list to what the verdicts say (`settleMutes`). Between them a muted post that has a row stays accepted, so the
/// bounds, the order and the rows agree; once its row is gone (`removalApplied(_:)`) it is one of the `hidden` ones.
extension HomeMaterializer {
  func isMuted(_ post: HomePost) -> Bool {
    guard post.id != alwaysShown else { return false }
    return mutedNotes.contains(post.id) || post.repostTarget.map(mutedNotes.contains) == true || isAboutAnother(post)
  }

  /// A row about a post its tags called the account's, stored since and somebody else's: it leaves as a muted one does.
  /// Not a zap: whoever's post it names, the account got it.
  private func isAboutAnother(_ post: HomePost) -> Bool {
    guard let activityAccount, let activity = post.activity, !activity.isZap,
      let note = post.card.flatMap({ targets[$0.id] })
    else {
      return false
    }
    return note.author != activityAccount
  }

  func isRow(_ kind: Int) -> Bool {
    kind == 1 || kind == 6 || (activityAccount != nil && (kind == 7 || kind == ZapReceipt.kind))
  }

  /// An accepted post this list leaves out as soon as its row may go.
  public func leaves(_ id: EventID) -> Bool {
    guard !collapsesMuted, !removed.contains(id), let post = posts[id] else { return false }
    return isMuted(post)
  }

  /// Every note a new verdict may change something of: the accepted posts and the notes their cards show.
  public var heldNotes: [EventID] { Set(posts.keys).union(targets.keys).sorted() }

  /// The newest and the oldest post this list read, those it leaves out for a mute included.
  public var newestRead: HomeOrder? { [hidden.values.map(\.order).min(), order.first].compactMap(\.self).min() }
  public var oldestRead: HomeOrder? { [hidden.values.map(\.order).max(), order.last].compactMap(\.self).max() }

  /// Every post read that a mute leaves out, also one whose row waits to go; not those their authors deleted.
  public var leftOut: [HomeHiddenPost] {
    hidden.filter { deletions[$0]?.contains($1.author) != true }.map(\.value)
      + posts.filter { leaves($0.key) }.map { HomeHiddenPost($0.value) }
  }

  /// `muted` are the muted ones among `events`, whatever was known of these before: a note no row or card shows is
  /// judged only when it is read again. `nil`: nobody judged them, so what is known stands.
  mutating func take(_ muted: Set<EventID>?, on events: [Event]) {
    guard let muted else { return }
    if !mutedNotes.isEmpty { for event in events { mutedNotes.remove(event.id) } }
    mutedNotes.formUnion(muted)
  }

  /// A verdict by older rules than the last: it counts only for the notes this list does not hold, which it leaves out
  /// rather than show and take away again. The others were judged since.
  public mutating func presume(_ muted: Set<EventID>) {
    mutedNotes.formUnion(muted.filter { posts[$0] == nil && targets[$0] == nil })
  }

  /// `post` as this list takes it: collapsed when it is muted, or `nil` where muted posts are left out.
  mutating func taken(_ post: HomePost) -> HomePost? {
    var post = post
    hidden[post.id] = nil
    guard isMuted(post) else { return post }
    guard collapsesMuted else {
      hidden[post.id] = HomeHiddenPost(post)
      return nil
    }
    post.mute = .collapsed
    return post
  }

  /// A muted post without a row goes: it is no accepted post any more. Not `removed`, which is for good.
  mutating func hide(_ id: EventID) -> HomeOrder? {
    guard leaves(id), let post = posts.removeValue(forKey: id) else { return nil }
    hidden[id] = HomeHiddenPost(post)
    if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
    for note in [post.card?.id, post.repostedPost?.card?.id].compactMap(\.self) {
      waitingCards[note]?.remove(id)
      if waitingCards[note]?.isEmpty == true { waitingCards[note] = nil }
    }
    return post.order
  }

  /// New verdicts: `muted` are the muted ones `among` the notes judged. `drawn`: the post its row draws now, `nil`
  /// without a row. Rows keep their height: a muted post dims, a card that draws a muted note keeps its box, and what
  /// is no longer muted stays as small as it is until a pull. A post without a row takes the verdict whole.
  public mutating func judged(
    _ muted: Set<EventID>, among judged: Set<EventID>, drawn: (EventID) -> HomePost?
  ) -> (changed: [EventID], left: [EventID]) {
    mutedNotes = mutedNotes.subtracting(judged).union(muted)
    var (changed, left): ([EventID], [EventID]) = ([], [])
    for id in posts.keys.sorted() where !removed.contains(id) {
      let row = drawn(id)
      if row == nil, leaves(id) {
        removalApplied(id)
        left.append(id)
        continue
      }
      guard let before = posts[id] else { continue }
      var post = before
      switch (isMuted(post), post.mute) {
      case (true, .none): post.mute = row == nil ? .collapsed : .dimmed
      case (false, .dimmed), (false, .revealed): post.mute = .none
      case (false, .collapsed) where row == nil: post.mute = .none
      default: break
      }
      post = withMutedCards(post, drawn: row)
      guard post != before else { continue }
      posts[id] = post
      changed.append(id)
    }
    return (changed, left)
  }

  /// A pull to refresh: every post and card shows what the verdicts say, a change of the row's layout where its height
  /// changes. `leaving`: the muted posts this list leaves out, whose rows go.
  public mutating func settleMutes() -> (changed: [EventID], leaving: [EventID]) {
    var (changed, leaving): ([EventID], [EventID]) = ([], [])
    for id in posts.keys.sorted() where !removed.contains(id) {
      guard !leaves(id) else {
        leaving.append(id)
        continue
      }
      guard let before = posts[id] else { continue }
      var post = before
      if !isMuted(post) {
        post.mute = .none
      } else if post.mute != .revealed {
        post.mute = .collapsed
      }
      post = withMutedCards(post, drawn: nil)
      guard post != before else { continue }
      posts[id] = post
      changed.append(id)
    }
    return (changed, leaving)
  }

  /// Whether a card of `post` never draws its stored note `id`: a quote card for a muted note, a repost for any mute
  /// that reaches it, unless its row is collapsed and a tap shows it.
  func withholds(_ id: EventID, in post: HomePost) -> Bool {
    guard post.repostTarget == id else { return id != alwaysShown && mutedNotes.contains(id) }
    return isMuted(post) && (post.mute == .none || post.mute == .dimmed)
  }

  /// `post` with its cards under the verdicts now (`judged`); `drawn` is `nil` where no row holds them to a height.
  private mutating func withMutedCards(_ post: HomePost, drawn: HomePost?) -> HomePost {
    guard let card = post.card, let note = targets[card.id] else { return post }
    let withheld = withholds(card.id, in: post)
    let returns = card.state == .muted && drawn == nil
    var post = post
    if case .repost(let target, let author, let shown) = post.body {
      if withheld ? drawn?.repostedPost == nil : returns { return filled(post, with: note, batch: [:]) }
      guard let shown else { return post }
      let updated = withMutedCards(shown, drawn: drawn?.repostedPost)
      post.body = .repost(target: target, targetAuthor: author, post: updated)
      return post
    }
    if withheld, card.post != nil, drawn?.quotedPost != nil {
      post.card?.isDimmed = true
      return post
    }
    if withheld || returns { return filled(post, with: note, batch: [:]) }
    post.card?.isDimmed = false
    return post
  }
}
