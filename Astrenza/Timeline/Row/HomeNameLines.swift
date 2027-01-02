import AstrenzaDesign
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources

/// The two lines beside a post's avatar (docs/spec.md, "A post in a list"): the name with the time, and under it the
/// address or the short key, with the time beside that where the letters are so large that a date would leave a few of
/// the name. Both are there for every post and of a fixed height, so a profile, or the answer to whether the address
/// names its writer, changes what they say and moves nothing.
struct HomeNameLines: View {
  let post: HomePost
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let isBelow = dynamicTypeSize >= (AppPreferences.shared.absoluteTimes ? .xxxLarge : .accessibility1)
    VStack(alignment: .leading, spacing: 0) {
      HomeNameLine(
        author: post.author, profile: post.profile, picturesReady: post.resolved.picturesReady,
        createdAt: isBelow ? nil : post.createdAt, isProtected: post.isProtected
      ) { PostSigns(post: post) }
      HStack(spacing: 4) {
        HomeAddressLine(
          author: post.author, profile: post.profile, verdict: post.resolved.nip05, isBesideTime: isBelow)
        if isBelow {
          Spacer(minLength: 4)
          PostSigns(post: post)
          if post.isProtected { ProtectedMark() }
          HomeRowTime(createdAt: post.createdAt)
        }
      }
    }
  }
}

/// The first line: the stored profile's name (its custom emoji as fixed glyphs), else the short key; the `@name` where
/// it says something else; the time at the right edge, and before it the mark of a protected post and what the buttons
/// would tell where the post has none (`PostSigns`). The `@name` gives way first, then the name.
struct HomeNameLine<Signs: View>: View {
  let author: PublicKey
  let profile: HomeProfile?
  /// See `HomeAvatarCircle.picturesReady`: the name draws its custom emoji.
  let picturesReady: Int
  /// Nil: the line below says it.
  let createdAt: Int64?
  let isProtected: Bool
  /// Before the time, on its line.
  @ViewBuilder let signs: Signs
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.nameLineHeight
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    HStack(spacing: 4) {
      NameAndHandle(name: name.font(.role(.rowName)), handle: profile?.handle)
        .layoutPriority(0.5)
      Spacer(minLength: 4)
      if let createdAt {
        signs
        if isProtected { ProtectedMark() }
        HomeRowTime(createdAt: createdAt, isBesideName: true)
      }
    }
    .frame(height: height)
  }

  private var name: Text {
    guard let profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.fitting(author, dynamicTypeSize))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .subheadline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// The two lines where somebody is shown larger than beside a post and without a time: in an opened post, and in a list
/// of people.
struct HomePersonLines: View {
  let person: PublicKey
  let profile: HomeProfile?
  /// See `HomeAvatarCircle.picturesReady`: the name draws its custom emoji.
  let picturesReady: Int
  let verdict: NIP05Verdict?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      NameAndHandle(name: name.font(.role(.personName)), handle: profile?.handle, handleFont: .role(.rowText))
      HomeAddressLine(author: person, profile: profile, verdict: verdict)
    }
  }

  private var name: Text {
    guard let profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.fitting(person, dynamicTypeSize))
    }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile.emoji), style: .headline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}

/// A name and after it, fainter, the `@name`, on one line of a post, a profile or an opened post.
struct NameAndHandle: View {
  let name: Text
  let handle: String?
  var handleFont = Font.role(.detail)
  /// Less than this of a handle would be a letter or two.
  @ScaledMetric(relativeTo: .footnote) private var leastHandle: CGFloat = 44

  var body: some View {
    NameAndHandleLayout(leastHandle: leastHandle) {
      name
      if let handle {
        Text(verbatim: "@\(handle)").font(handleFont).foregroundStyle(.textSecondary).clipped()
      }
    }
    .lineLimit(1)
  }
}

/// The name in as much room as it needs, and what is left for the `@name`: all of it, or its beginning. Too little for a
/// beginning shows none, which an `HStack` cannot say.
struct NameAndHandleLayout: Layout {
  let leastHandle: CGFloat
  static let gap: CGFloat = 4

  /// The two widths in `width`, from what each would take. A line gets its own width back rounded to pixels: a point less
  /// than a text wants still holds it.
  static func widths(in width: CGFloat, name: CGFloat, handle: CGFloat, leastHandle: CGFloat) -> (CGFloat, CGFloat) {
    guard name <= width + 1 else { return (width, 0) }
    let room = width - name - gap
    if handle <= room + 1 { return (name, handle) }
    return (name, room < leastHandle ? 0 : room)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let widths = widths(in: proposal.width ?? .infinity, subviews)
    let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    return CGSize(width: widths.0 + (widths.1 > 0 ? Self.gap + widths.1 : 0), height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    let widths = widths(in: bounds.width, subviews)
    var x = bounds.minX
    var baseline: CGFloat?
    for (subview, width) in zip(subviews, [widths.0, widths.1]) {
      let size = ProposedViewSize(width: width, height: nil)
      let dimensions = subview.dimensions(in: size)
      let line = baseline ?? bounds.midY - dimensions.height / 2 + dimensions[.firstTextBaseline]
      baseline = line
      subview.place(at: CGPoint(x: x, y: line - dimensions[.firstTextBaseline]), proposal: size)
      x += width + Self.gap
    }
  }

  private func widths(in width: CGFloat, _ subviews: Subviews) -> (CGFloat, CGFloat) {
    let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
    guard let name = ideal.first else { return (0, 0) }
    return Self.widths(
      in: width, name: name, handle: ideal.count > 1 ? ideal[1] : 0, leastHandle: leastHandle)
  }
}

/// The line under a name, on a post, on a profile and in an opened post: the NIP-05 address with what its server says
/// of it, else the short key, or nothing where the short key stands in for the name already. Under a planet's name it is
/// the key's end: two planets can have one name, and how a key begins is often chosen to say whose it is.
struct HomeAddressLine: View {
  let author: PublicKey
  let profile: HomeProfile?
  let verdict: NIP05Verdict?
  /// It shares its line, and is as large as the time there: larger, two letters of it would be left.
  var isBesideTime = false
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.addressLineHeight
  @ScaledMetric(relativeTo: .footnote) private var markWidth = TimelineLayoutPolicy.addressMarkWidth
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    HStack(spacing: 3) {
      // The end of an address says whose it is, and that of a key tells two apart.
      Text(verbatim: text).font(.role(.detail)).foregroundStyle(.textSecondary).lineLimit(1)
        .truncationMode(profile?.nip05 == nil ? .head : .middle)
      if profile?.nip05 != nil {
        // Its place is kept from the start: a long address is not cut anew when the answer comes.
        ZStack { mark }.font(.role(.smallest)).frame(width: markWidth)
      }
    }
    .dynamicTypeSize(...(isBesideTime ? GrowthLimit.overlay.size : .accessibility5))
    .frame(height: height)
  }

  private var text: String {
    if let address = profile?.nip05 { return address.shown }
    if profile?.name == nil { return "" }
    return isBesideTime || profile?.isMasked == true
      ? HomeKeyLabel.end(author) : HomeKeyLabel.fitting(author, dynamicTypeSize)
  }

  /// It says where the address points, never who somebody is.
  @ViewBuilder private var mark: some View {
    switch verdict {
    case .verified:
      Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.textSecondary)
        .accessibilityLabel("The address points to this account")
        .accessibilityIdentifier("address.points")
    case .notVerified:
      Image(systemName: "exclamationmark.triangle").foregroundStyle(.warningSign)
        .accessibilityLabel("The address does not point to this account")
        .accessibilityIdentifier("address.elsewhere")
    case nil: EmptyView()
    }
  }
}

extension HomeKeyLabel {
  /// A short key as a line can hold it: at the largest letters with fewer of its own, for cut in the middle once more it
  /// would lose its end, which tells two apart.
  static func fitting(_ key: PublicKey, _ size: DynamicTypeSize) -> String {
    switch size {
    case .accessibility5: String(end(key).suffix(5))
    case .accessibility4: end(key)
    case .accessibility1, .accessibility2, .accessibility3: shortest(key)
    default: short(key)
    }
  }
}
