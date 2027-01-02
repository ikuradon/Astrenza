import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources
import UIKit

/// What a card shows, read from the store from the moment the finger rests: most often it is there when the card is.
@MainActor @Observable
final class CardReading<Value: Sendable> {
  private(set) var value: Value?
  /// Nil once it was asked.
  @ObservationIgnored private var read: (@MainActor () async -> Value?)?

  init(_ read: @escaping @MainActor () async -> Value?) { self.read = read }

  @discardableResult func begin() -> CardReading {
    if let read { Task { value = await read() } }
    read = nil
    return self
  }
}

/// How a card looks in a list UIKit draws: the preview of a menu stands outside of every SwiftUI view.
struct PressCardLook {
  let route: PictureRoute?
  let dynamicTypeSize: DynamicTypeSize
  let style: UIUserInterfaceStyle
  let accent: Accent

  /// As large as it is now: a preview keeps the size it opened with.
  @MainActor func preview(_ card: some View) -> UIViewController {
    let screen = UIHostingController(
      rootView: card.environment(\.pictureRoute, route).environment(\.dynamicTypeSize, dynamicTypeSize))
    screen.overrideUserInterfaceStyle = style
    screen.traitOverrides.accent = accent
    screen.view.tintColor = .appAccent
    screen.preferredContentSize = screen.sizeThatFits(
      in: CGSize(width: PersonCard.width, height: .greatestFiniteMagnitude))
    return screen
  }
}

/// Who somebody is, for a long press on their picture (docs/spec.md, "Long press"): their banner, their picture, their
/// names and address, their biography, and the numbers this device has. Only pictures are loaded for it, as everywhere.
struct PersonCard: View {
  let person: PressedPerson
  let reading: CardReading<PersonGlance>
  /// The card opened before the store had answered: it keeps room for what is still to come.
  @State private var keepsRoom: Bool
  @State private var pictures = AccountPictures()
  @ScaledMetric(relativeTo: .body) private var side = 64.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.pictureRoute) private var route

  static let width: CGFloat = 320
  private static let banner: CGFloat = 104
  private static let ring: CGFloat = 3
  private static let bioLines = 4

  init(person: PressedPerson, reading: CardReading<PersonGlance>) {
    (self.person, self.reading) = (person, reading)
    _keepsRoom = State(initialValue: reading.value == nil)
  }

  private var header: ProfileHeader? { reading.value?.header }
  private var profile: HomeProfile? { header?.profile ?? person.profile }

  var body: some View {
    let side = min(side, 88)
    VStack(alignment: .leading, spacing: 0) {
      PersonCardBanner(person: person.key, profile: profile).frame(height: Self.banner).clipped()
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .bottom) {
          SheetAvatar(author: person.key, profile: profile, size: side)
            .padding(Self.ring)
            .background(Color(.secondarySystemGroupedBackground), in: .avatar(ring: Self.ring))
            .padding(.leading, -Self.ring)
          Spacer(minLength: 8)
          if header?.followsReader == true { FollowsYouMark() }
        }
        .padding(.top, -side / 2)
        HomePersonLines(
          person: person.key, profile: profile, picturesReady: pictures.ready, verdict: person.verdict)
        biography
        numbers
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 14)
    }
    .frame(width: Self.width, alignment: .leading)
    .background(Color(.secondarySystemGroupedBackground))
    .grows(to: .overlay)
    .task { reading.begin() }
    .task(id: header?.bio.emoji) {
      for (shortcode, url) in header?.bio.emoji ?? [:] where HomeTimelineSource.isLoadable(url) {
        pictures.load(
          [url], as: .emoji(named: shortcode), by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("press.person")
  }

  @ViewBuilder private var biography: some View {
    // What they say of themselves says who they are.
    let bio = profile?.isMasked == true ? ProfileBio() : header?.bio ?? ProfileBio()
    if keepsRoom || bio.text.contains(where: { !$0.isWhitespace }) {
      // Its links have their colour and open nothing: the whole card is the preview of a menu.
      HomeRichText.text(bio.runs, names: bio.names, style: .subheadline, size: dynamicTypeSize) {
        pictures.loaded[$0] ?? ResolverDisplay.shared.image($0, .emoji)
      }
      .font(.role(.quotedText))
      .lineLimit(Self.bioLines, reservesSpace: keepsRoom)
    }
  }

  @ViewBuilder private var numbers: some View {
    if let known = reading.value {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 12) {
          if let count = header?.followCount { Text("\(count) following") }
          if known.posts < PersonGlance.mostPosts {
            Text("\(known.posts) posts")
          } else {
            Text("\(known.posts) or more posts")
          }
        }
        .font(.role(.detailStrong))
        .lineLimit(1)
        Text("As far as this device knows").font(.role(.note)).foregroundStyle(.textSecondary)
      }
    } else {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: " ").font(.role(.detailStrong))
        Text(verbatim: " ").font(.role(.note))
      }
    }
  }
}

/// Their header image, or what stands for it (`ResolverDisplay.landscapeStandsIn`).
private struct PersonCardBanner: View {
  let person: PublicKey
  let profile: HomeProfile?
  @State private var pictures = AccountPictures()
  @State private var landscape: DecodedImage?
  @Environment(\.pictureRoute) private var route

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = profile?.banner.flatMap { pictures.loaded[$0] ?? display.image($0, ProfileHeader.bannerUse) }
    let hasLandscape = picture == nil && display.landscapeStandsIn(for: person, profile)
    let drawn = hasLandscape ? landscape ?? ImageCache.app.landscape(of: person) : picture
    Color(.systemGray5)
      // A landscape stands on its lower end.
      .overlay(alignment: hasLandscape ? .bottom : .center) {
        if let drawn { Image(decorative: drawn.cgImage, scale: 1).resizable().scaledToFill() }
      }
      .task(id: profile?.banner) {
        guard let banner = profile?.banner, HomeTimelineSource.isLoadable(banner) else { return }
        pictures.load([banner], as: ProfileHeader.bannerUse, by: route, mayDownload: !display.picturesWait)
      }
      .task(id: hasLandscape) { if hasLandscape { landscape = await ImageCache.app.drawLandscape(of: person) } }
      .accessibilityHidden(true)
  }
}

/// Who reacted to a post, or reposted and quoted it, for a long press on its heart or its repost button.
struct PostGlanceCard: View {
  let glance: PostGlance
  @ScaledMetric(relativeTo: .subheadline) private var sign = 24.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(glance.lines.enumerated()), id: \.offset) { _, line in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          picture(of: line.sign).frame(width: sign)
          Text(verbatim: Self.names(in: line)).lineLimit(2)
          Spacer(minLength: 8)
          Text(line.count, format: .number).foregroundStyle(.textSecondary)
        }
        .font(.role(.quotedText))
      }
      if glance.others > 0 {
        Text("And \(glance.others) other emoji").font(.role(.detail)).foregroundStyle(.textSecondary)
      }
      Text("As far as this device knows").font(.role(.note)).foregroundStyle(.textSecondary)
    }
    .padding(Space.banner)
    .frame(width: PersonCard.width, alignment: .leading)
    .background(Color(.secondarySystemGroupedBackground))
    .grows(to: .overlay)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("press.people")
  }

  @ViewBuilder private func picture(of sign: PostGlance.Sign) -> some View {
    switch sign {
    case .repost: Image(systemName: "arrow.2.squarepath").foregroundStyle(.doneSign)
    case .quote: Image(systemName: "quote.bubble").foregroundStyle(.textSecondary)
    case .emoji(.heart): Image(systemName: "heart.fill").foregroundStyle(.likeSign)
    case .emoji(let emoji):
      if let custom = emoji.custom {
        EmojiGlyph.text(
          url: custom.imageURL, picture: ResolverDisplay.shared.image(custom.imageURL, custom.use),
          person: custom.person, style: .subheadline, size: dynamicTypeSize)
      } else {
        Text(verbatim: emoji.content)
      }
    }
  }

  static func names(in line: PostGlance.Line) -> String {
    let others = line.others > 0 ? [String(localized: "\(line.others) others")] : []
    return (line.names.map(NotSentSection.line) + others).formatted(.list(type: .and))
  }
}

extension AccountWriter {
  /// What the store has of a person, and of what people did with a post.
  /// `isMasked`: as they are where the finger rests, for they are not masked on their own profile.
  func glance(at person: PublicKey, isMasked: Bool = false) -> CardReading<PersonGlance> {
    CardReading { [self, account, petnames = isMasked ? petnames.shown : petnames.names] in
      await read { try PersonGlance(of: person, for: account, in: $0, petnames: petnames) }
    }
  }

  func glance(_ subject: PostGlance.Subject, of post: EventID) -> CardReading<PostGlance> {
    CardReading { [self, rules = mutes.rules, petnames = petnames.shown] in
      await read { store in
        try PostGlance(subject, of: post, in: store, mutes: rules, petnames: petnames) { HomeKeyLabel.short($0) }
      }
    }
  }
}
