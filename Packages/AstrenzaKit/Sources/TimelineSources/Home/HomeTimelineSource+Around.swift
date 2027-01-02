import HomeTimeline
import NostrKit
import TimelineRows

/// Somebody's posts around a moment (docs/spec.md): a bounded list without a header that begins in the middle. Its first
/// posts are Home's window around a post (`ProfileFeed.posts(around:within:)`), with the one nearest to the moment where
/// a relaunch puts the post read last. Older posts load at its end row as on a profile, newer ones as the reader comes
/// near its first row. Those are newer than every post shown, so they go in above, compensated, like Home's new posts.
extension HomeTimelineSource {
  /// Everything `author` wrote, replies and reposts too. Which posts are there is the caller's to say (`MomentStretch`).
  public convenience init(
    postsOf author: PublicKey, account: PublicKey? = nil, mutes: MuteRules = .none,
    mutant: HomeTimelineMutant? = nil, host: HomeSourceHost
  ) {
    var materializer = HomeMaterializer(authors: [author], rowCap: .max)
    // Whoever asks for a muted person's posts wants to see them, as on their profile.
    materializer.collapsesMuted = mutes.people.contains(author)
    var state = ProfileListState(row: nil)
    state.author = author
    self.init(
      materializer: materializer, updates: .bounded, screen: TimelineScreen(countsUnread: false), account: account,
      profile: state, diagnosticsName: "around", mutes: mutes, mutant: mutant, host: host)
  }

  /// Puts the post nearest to `moment` at the top edge, and keeps it there until the reader moves the list. Of two as
  /// near as each other the older one. Call it after `start(_:context:cut:)`.
  public func open(at moment: Int64) {
    let nearest = materializer.order.reversed().min { abs($0.createdAt - moment) < abs($1.createdAt - moment) }
    guard let nearest else { return }
    requestRestore(TimelineAnchor(rowID: Self.rowID(nearest.id), offset: 0), holdsPosition: true)
  }

  /// Whether the list has newer posts to ask for, or is asking.
  public func setNewer(_ newer: NewerPosts) { if profile?.newer != newer { profile?.newer = newer } }

  /// The reader is near the first row, as `isNear` has it of the last ones: what stands above would be there before they
  /// get to it.
  func loadNewer(_ state: ProfileListState) {
    guard state.newer == .more, let first = rows.first, first.content.isPost,
      let below = growthHold?.screens(to: first.id),
      // Counted from the lower edge of the screen.
      below + 1 >= -HomeEndState.nearScreens
    else { return }
    setNewer(.loading)
    state.actions?(.loadNewer)
  }
}
