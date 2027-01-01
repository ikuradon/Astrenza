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
  /// The same line for a post that nothing mutes and that looks like spam (docs/spec.md, "Search and hashtags").
  case folded(SpamReason)
  /// Collapsed or folded, then tapped: the row draws the post from now on in this list.
  case revealed

  public var isOneLine: Bool {
    switch self {
    case .collapsed, .folded: true
    case .none, .dimmed, .revealed: false
    }
  }
}

/// The muted ones among some events, as one set of rules judged them.
public struct HomeMuteVerdict: Hashable, Sendable {
  public static let none = HomeMuteVerdict(ids: [], version: 0)

  public var ids: Set<EventID>
  /// The rules' (`MuteRules.version`): a source that has newer ones judges again.
  public let version: Int
  /// What looks like spam in the posts, in a list that folds it (`SpamRules`).
  public var spam: [EventID: SpamSigns] = [:]

  public init(ids: Set<EventID>, version: Int, spam: [EventID: SpamSigns] = [:]) {
    self.ids = ids
    self.version = version
    self.spam = spam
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

  /// With what looks like spam among the `posts`, in a list that folds it.
  public func verdict(on posts: [Event], context: [Event], spam: SpamRules?) -> HomeMuteVerdict {
    HomeMuteVerdict(ids: muted(among: posts + context), version: version, spam: spam?.signs(in: posts) ?? [:])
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
///
/// A post that looks like spam folds when the list takes it in, so a later copy, or one more post of the same person,
/// folds itself and never the one that shows. A pull judges it again too: somebody followed meanwhile has their posts
/// whole, and other rules count from then on.
extension HomeMaterializer {
  func isMuted(_ post: HomePost) -> Bool {
    guard post.id != alwaysShown else { return false }
    return mutedNotes.contains(post.id) || post.repostTarget.flatMap(articles.shown).map(mutedNotes.contains) == true
      || isAboutAnother(post)
  }

  /// A row about a post its tags called the account's, stored since and somebody else's: it leaves as a muted one does.
  /// Not a zap: whoever's post it names, the account got it.
  private func isAboutAnother(_ post: HomePost) -> Bool {
    guard let activityAccount, let activity = post.activity, !activity.isZap,
      let note = post.card.flatMap({ target($0.name) })
    else {
      return false
    }
    return note.author != activityAccount
  }

  /// Whether a card or a line that shows this note says that it is muted.
  func isMutedNote(_ id: EventID) -> Bool { id != alwaysShown && mutedNotes.contains(id) }

  func isRow(_ kind: Int) -> Bool {
    kind == 1 || kind == 6 || (takesEveryPost && PostKinds.drawn.contains(kind))
      || (activityAccount != nil && (kind == 7 || kind == ZapReceipt.kind))
  }

  /// An accepted post this list leaves out as soon as its row may go.
  public func leaves(_ id: EventID) -> Bool {
    guard let row = activityRows?.rows[id] else { return isLeftOut(id) }
    return row.entries.allSatisfy { isLeftOut($0.order.id) }
  }

  func isLeftOut(_ id: EventID) -> Bool {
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
      + posts.filter { isLeftOut($0.key) }.map { HomeHiddenPost($0.value) }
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

  /// What looks like spam in some posts, before the list takes them in or judges those it has again.
  public mutating func learn(_ spam: [EventID: SpamSigns]) { self.spam.learn(spam) }

  /// How a post that nothing mutes shows.
  private mutating func unmuted(_ post: HomePost) -> HomeMute {
    // One that a mute takes out of the list is no post that another repeats.
    let isHeld = spam.first(sayingTheSameAs: post.id).map {
      posts[$0] != nil && !removed.contains($0) && !isLeftOut($0)
    }
    let near = spam.whole(near: post)
    let gone = near.filter { removed.contains($0.id) || posts[$0.id].map(isMuted) ?? true }
    spam.forget(gone, by: post.author)
    let reason = spam.reason(for: post, isFirstHeld: isHeld ?? false, wholeNearby: near.count - gone.count)
    return reason.map(HomeMute.folded) ?? .none
  }

  /// `post` as this list takes it: collapsed when it is muted, or `nil` where muted posts are left out; folded when it
  /// looks like spam.
  mutating func taken(_ post: HomePost) -> HomePost? {
    var post = post
    hidden[post.id] = nil
    guard isMuted(post) else {
      post.mute = unmuted(post)
      return post
    }
    guard collapsesMuted else {
      hidden[post.id] = HomeHiddenPost(post)
      return nil
    }
    post.mute = .collapsed
    return post
  }

  /// A muted post without a row goes: it is no accepted post any more. Not `removed`, which is for good.
  mutating func hide(_ id: EventID) -> HomeOrder? {
    guard isLeftOut(id), let post = posts.removeValue(forKey: id) else { return nil }
    // The pinned post's row is no post that was read.
    if id != Self.pinRow { hidden[id] = HomeHiddenPost(post) }
    if let index = order.firstIndex(of: post.order) { order.remove(at: index) }
    stopWaiting(post)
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
      let row = drawn(activityRows?.row(of: id) ?? id)
      if row == nil, isLeftOut(id) {
        if activityRows == nil { removalApplied(id) }
        left.append(id)
        continue
      }
      guard let before = posts[id] else { continue }
      var post = before
      post.mute = judgedMute(of: post, hasRow: row != nil)
      post = withMutedCards(post, drawn: row)
      guard post != before else { continue }
      posts[id] = post
      changed.append(id)
    }
    guard activityRows != nil else { return (changed, left) }
    let gone = takeOut(left)
    for id in gone.emptied { removalApplied(id) }
    return (judgedRows(of: changed, and: gone.others), gone.emptied)
  }

  /// The user hid the post `note` in the row `id`, which shows it at once, without a pull: the row is one line from now
  /// on, or it leaves a list without muted posts. The other rows wait for the verdict (`judged`) and the next pull.
  public mutating func hid(_ note: EventID, in id: EventID) -> (changed: [EventID], leaving: [EventID]) {
    mutedNotes.insert(note)
    guard !leaves(id) else { return ([], [id]) }
    guard !isRemoved(id), var post = posts[id], isMuted(post) else { return ([], []) }
    post.mute = .collapsed
    posts[id] = withMutedCards(post, drawn: nil)
    return ([id], [])
  }

  /// How `post` shows under new verdicts, at the height of the row it has.
  private mutating func judgedMute(of post: HomePost, hasRow: Bool) -> HomeMute {
    switch (isMuted(post), post.mute) {
    case (true, .none): hasRow ? .dimmed : .collapsed
    case (true, .folded): .collapsed
    // What a tap opened in a list without muted posts was folded as spam.
    case (true, .revealed) where !collapsesMuted: .dimmed
    case (false, .dimmed), (false, .revealed): unmuted(post).isOneLine ? .revealed : .none
    case (false, .collapsed) where !hasRow, (false, .folded) where !hasRow: unmuted(post)
    default: post.mute
    }
  }

  /// A pull to refresh: every post and card shows what the verdicts say, a change of the row's layout where its height
  /// changes. `leaving`: the muted posts this list leaves out, whose rows go.
  public mutating func settleMutes() -> (changed: [EventID], leaving: [EventID]) {
    var (changed, leaving): ([EventID], [EventID]) = ([], [])
    // From the top: of posts that say the same and were not judged before, the upper one stays whole. `order` has them
    // so, without the pinned one and an opened post's cards. No sort: every pull comes here, on the main actor.
    for id in [Self.pinRow] + openedCards + order.map(\.id) {
      guard !isLeftOut(id) else {
        leaving.append(id)
        continue
      }
      guard let before = posts[id] else { continue }
      var post = before
      let settled = isMuted(post) ? .collapsed : unmuted(post)
      if !settled.isOneLine || post.mute != .revealed { post.mute = settled }
      post = withMutedCards(post, drawn: nil)
      guard post != before else { continue }
      posts[id] = post
      changed.append(id)
    }
    guard activityRows != nil else { return (changed, leaving) }
    // A row that others are still in stays, without them; one that goes keeps them until it went.
    let (whole, parts) = wholeRows(among: leaving)
    let gone = takeOut(parts)
    return (judgedRows(of: changed, and: gone.others), whole)
  }

  /// Whether a card of `post` never draws its stored note `id`: a quote card for a muted note, a repost for any mute
  /// that reaches it, unless its row is collapsed and a tap shows it.
  func withholds(_ id: EventID, in post: HomePost) -> Bool {
    guard post.repostTarget.flatMap(articles.shown) == id else { return isMutedNote(id) }
    return isMuted(post) && (post.mute == .none || post.mute == .dimmed)
  }

  /// `post` with its cards under the verdicts now (`judged`); `drawn` is `nil` where no row holds them to a height.
  private mutating func withMutedCards(_ post: HomePost, drawn: HomePost?) -> HomePost {
    var post = withMutedAnswer(post)
    guard let card = post.card, let id = articles.shown(card.name), let note = targets[id] else { return post }
    let withheld = withholds(id, in: post)
    let returns = card.state == .muted && drawn == nil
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
