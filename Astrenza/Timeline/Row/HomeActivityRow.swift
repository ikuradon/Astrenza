import AstrenzaDesign
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources
import ZapCore

/// What people did with one post of the account (docs/spec.md, "Mentions"): the sign of it and their avatars, the sentence
/// that says it, and the post as the card a quoted one has everywhere. Somebody alone has all of that on one line, several
/// have the sentence on a line of its own, and so has everybody at the accessibility text sizes. A zap says how much and
/// its comment as well, and has no card when it is for the person.
///
/// Every line has its height from the first frame on: a name, an avatar or an emoji that arrives later draws inside it.
/// The line that several have, and what the card draws, are declared height changes of the row (`HomeRowLayout`). Whoever
/// joins a row on the screen, or goes from it, shows in the lines it has: the line comes and goes out of sight.
struct HomeActivityRow: View {
  let post: HomePost
  let activity: HomeActivity
  @Environment(\.rowLook) private var look

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HomeActivityTop(post: post, activity: activity)
      if case .zap(_, let comment?) = activity {
        Text(verbatim: comment)
          .font(.role(.rowText))
          .lineLimit(3)
          .padding(.top, TimelineLayoutPolicy.activityAmountSpacing)
          .accessibilityIdentifier("row.zap.comment")
      }
      if post.card != nil {
        HomeQuoteCard(post: post, row: post.id).padding(.top, look.activityCardSpacing)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      // Until the card draws the post, nothing else in the row opens it.
      if let card = post.card { HomeOpensNote(name: card.name, hasText: post.quotedPost != nil) }
    }
  }
}

/// Who, and what they did. One element for VoiceOver, which says it as one sentence.
private struct HomeActivityTop: View {
  let post: HomePost
  let activity: HomeActivity
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look

  var body: some View {
    let isSeveral = post.crowd?.isSeveral == true
    let isApart = isSeveral || dynamicTypeSize.isAccessibilitySize
    VStack(alignment: .leading, spacing: 0) {
      HomeActivityPeople(post: post, activity: activity, saysWhat: !isApart)
        // As the time does: the largest text would leave no room for anybody.
        .grows(to: .overlay)
      if isApart {
        HomeActivitySentenceButton(post: post, activity: activity)
          .padding(.top, look.sentenceSpacing)
      }
      if case .zap(let satoshis, _) = activity {
        Text(verbatim: ZapText.sats(satoshis))
          .font(.role(.amount))
          .lineLimit(1)
          // Never cut: smaller where the line is too short for it, and only there.
          .shrinks(.amount, toFit: true)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, TimelineLayoutPolicy.activityAmountSpacing)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(HomeActivityRow.spoken(post, activity))
    .accessibilityValue(HomeRowTime.text(post.createdAt))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { actions.openPeople(of: post) }
    // On the sentence.
    .accessibilityActivationPoint(UnitPoint(x: 0.4, y: isApart ? 0.75 : 0.2))
    .accessibilityIdentifier(isSeveral ? "row.activity.people" : "row.activity.author")
  }
}

/// The sign, the avatars and the time, and for somebody alone the sentence between them.
private struct HomeActivityPeople: View {
  let post: HomePost
  let activity: HomeActivity
  let saysWhat: Bool
  @ScaledMetric(relativeTo: .subheadline) private var size = TimelineLayoutPolicy.activityAvatarSize

  var body: some View {
    HStack(spacing: TimelineLayoutPolicy.activityGap) {
      HomeActivitySign(activity: activity)
      if saysWhat {
        HomeActivityFace(post: post, person: post, size: size)
        HomeActivitySentenceButton(post: post, activity: activity)
      } else {
        GeometryReader { place in faces(in: place.size.width) }
      }
      HomeRowTime(createdAt: post.createdAt)
    }
    .frame(height: size)
  }

  /// The newest first, as many as fit, then how many more there are: a long number takes the room of one avatar more.
  @ViewBuilder
  private func faces(in width: CGFloat) -> some View {
    let gap = TimelineLayoutPolicy.activityAvatarGap
    let (known, count) = (post.people.count, post.crowd?.count ?? 1)
    let room = Int((width + gap) / (size + gap))
    if count <= min(room, known) {
      faces(count, of: count)
    } else {
      let shown = max(1, min(room - 1, known))
      ViewThatFits(in: .horizontal) {
        faces(shown, of: count)
        faces(max(1, shown - 1), of: count)
      }
    }
  }

  private func faces(_ shown: Int, of count: Int) -> some View {
    HStack(spacing: TimelineLayoutPolicy.activityAvatarGap) {
      ForEach(post.people.prefix(shown), id: \.id) { HomeActivityFace(post: post, person: $0, size: size) }
      if count > shown { HomeActivityMore(post: post, count: count - shown, size: size) }
    }
  }
}

/// Somebody's avatar, which opens their profile; in mobile data mode, while their pictures wait, it shows a load icon,
/// and a tap loads what waits in the whole row.
private struct HomeActivityFace: View {
  let post: HomePost
  let person: HomePost
  let size: CGFloat
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let isWaiting = ResolverDisplay.shared.waits(for: person.profile)
    Button {
      if isWaiting { actions.loadPictures(of: post) } else { actions.openAuthor(person.author) }
    } label: {
      HomeAvatarCircle(
        author: person.author, profile: person.profile, picturesReady: person.resolved.picturesReady, size: size,
        waiting: isWaiting
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .pressed(.person(PressedPerson(key: person.author, profile: person.profile, second: person.createdAt)))
  }
}

/// How many people have no avatar in the row, in a circle that grows with a long number: it opens the list of them all.
private struct HomeActivityMore: View {
  let post: HomePost
  let count: Int
  let size: CGFloat
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.openPeople(of: post)
    } label: {
      Text(verbatim: "+\(count.formatted(.number.notation(.compactName)))")
        .font(.role(.badge))
        .foregroundStyle(.textSecondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 3)
        .frame(minWidth: size)
        .frame(height: size)
        .background(.control, in: .capsule)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct HomeActivitySign: View {
  let activity: HomeActivity
  @ScaledMetric(relativeTo: .subheadline) private var size = TimelineLayoutPolicy.activitySignSize
  @ScaledMetric(relativeTo: .subheadline) private var width = TimelineLayoutPolicy.activitySignWidth

  var body: some View {
    sign.font(.system(size: size)).frame(width: width)
  }

  /// A reaction's is the heart whatever the emoji, which the sentence says.
  private var sign: some View {
    switch activity {
    case .reaction: Image(systemName: "heart.fill").foregroundStyle(.likeSign)
    case .repost: Image(systemName: "arrow.2.squarepath").foregroundStyle(.doneSign)
    case .zap: Image(systemName: "bolt.fill").foregroundStyle(.zapSign)
    }
  }
}

extension TimelineRowActions {
  /// The profile of the one person a row of Mentions tells of, or the list of them all.
  @MainActor func openPeople(of post: HomePost) {
    guard let crowd = post.crowd, crowd.count > 1, let about = post.quotedPost?.id ?? post.card?.name.id else {
      return openAuthor(post.author)
    }
    perform(.showPeople(about, post.signs.first?.activity?.emoji.map(PostReactionsPart.reaction) ?? .reposts))
  }

  /// Every picture of the row that waits for a tap.
  @MainActor func loadPictures(of post: HomePost) {
    let display = ResolverDisplay.shared
    for job in post.waitingForAvatarTap(
      ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
    { perform(.load(job)) }
  }
}

extension ResolverDisplay {
  /// A tap loads somebody's avatar, or an emoji of their name (R7: the cache alone serves them before).
  fileprivate func waits(for profile: HomeProfile?) -> Bool {
    guard picturesWait, let profile else { return false }
    return !profile.waitingForTap(ready: { image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable).isEmpty
  }
}

extension HomeActivityRow {
  /// What VoiceOver says of the row's top; the card speaks for itself.
  static func spoken(_ post: HomePost, _ activity: HomeActivity) -> String {
    let name = post.profile?.name ?? HomeKeyLabel.short(post.author)
    if case .zap(let satoshis, _) = activity { return spokenZap(ZapText.sats(satoshis), by: name, for: post.card) }
    // The pictures of two people are the same words.
    let words = post.signs.compactMap(\.activity?.emoji?.spoken)
      .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    let (deed, emoji) = (HomeActivityDeed(post), words.formatted(.list(type: .and)))
    let others = (post.crowd?.count ?? 1) - 1
    return others > 0 ? spoken(deed, by: name, and: others, with: emoji) : spoken(deed, by: name, with: emoji)
  }

  private static func spoken(_ deed: HomeActivityDeed, by name: String, with emoji: String) -> String {
    switch deed {
    case .reposted: String(localized: "\(name) reposted your post")
    case .liked: String(localized: "\(name) liked your post")
    case .reacted: String(localized: "\(name) reacted with \(emoji) to your post")
    case .likedAndReposted: String(localized: "\(name) liked and reposted your post")
    case .reactedAndReposted: String(localized: "\(name) reacted with \(emoji) to your post and reposted it")
    }
  }

  private static func spoken(
    _ deed: HomeActivityDeed, by name: String, and others: Int, with emoji: String
  ) -> String {
    switch deed {
    case .reposted: String(localized: "\(name) and \(others) others reposted your post")
    case .liked: String(localized: "\(name) and \(others) others liked your post")
    case .reacted: String(localized: "\(name) and \(others) others reacted with \(emoji) to your post")
    case .likedAndReposted: String(localized: "\(name) and \(others) others liked and reposted your post")
    case .reactedAndReposted:
      String(localized: "\(name) and \(others) others reacted with \(emoji) to your post and reposted it")
    }
  }

  /// The post a zap names may be somebody else's, and until it is stored nobody knows.
  private static func spokenZap(_ sats: String, by name: String, for card: HomeCardNote?) -> String {
    guard let card else { return String(localized: "\(name) zapped you \(sats)") }
    guard let author = card.post?.author, author == card.hints.author else {
      return String(localized: "\(name) zapped you \(sats) for a post")
    }
    return String(localized: "\(name) zapped your post with \(sats)")
  }
}
