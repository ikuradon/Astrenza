import HTTPFetch
import HomeTimeline
import NostrKit
import RelayCore
import RelayPool
import ResolverCore
import Resolvers
import SwiftUI
import SyncCore
import TimelineSources

extension PublicImageLoader {
  /// The app's one image loader: one session for every image from a profile or a note (decision 0002, "Loads from
  /// untrusted URLs").
  static let app = PublicImageLoader(
    loader: PublicHTTPSLoader(
      userAgent: RelayPoolConfiguration(seed: 0).userAgent, meter: DataUseMeter.app.of(.pictures)))
}

extension PublicHTTPSLoader {
  /// For a picture the user asked for: a large one over a slow line takes longer than a list waits.
  fileprivate static let originals = PublicHTTPSLoader(
    userAgent: RelayPoolConfiguration(seed: 0).userAgent, bodyTimeout: 50, meter: DataUseMeter.app.of(.pictures))
}

extension EnvironmentValues {
  /// Where views load images from untrusted URLs; tests and previews can put another loader here.
  @Entry var publicImages: PublicImageLoader = .app
}

/// An image from an untrusted URL, decoded to the size it is shown at, inside a frame the caller fixes. The placeholder
/// shows until the image has loaded, and stays when it cannot load.
struct PublicImage<Placeholder: View>: View {
  let url: URL?
  /// The side of the square box the image fills, in points.
  let side: CGFloat
  @ViewBuilder let placeholder: () -> Placeholder

  @Environment(\.publicImages) private var images
  @Environment(\.displayScale) private var displayScale
  @State private var loaded: (url: URL, image: DecodedImage)?

  var body: some View {
    ZStack {
      if let loaded, loaded.url == url {
        Image(decorative: loaded.image.cgImage, scale: displayScale).resizable().scaledToFill()
      } else {
        placeholder()
      }
    }
    .task(id: url) {
      guard let url else { return }
      let pixels = Int((side * displayScale).rounded(.up))
      guard let image = try? await images.image(at: url, filling: pixels), !Task.isCancelled
      else { return }
      loaded = (url, image)
    }
  }
}

/// What timeline rows draw resolved pictures from, and how a box offers its load in mobile data mode (decision 0002,
/// "Resolvers"). One for the app: a row reads it while it draws and while the container measures it, so both see the
/// same state.
@MainActor @Observable
final class ResolverDisplay {
  static let shared = ResolverDisplay()

  /// The app's picture cache; `nil` (placeholders only) until an account's resolvers run, and for the fixture account.
  @ObservationIgnored var images: ImageCache?
  /// Mobile data mode (R7): a link card's page waits for a tap on the card, and every picture shows only what the cache
  /// holds until a tap on its box (the avatar, the media box), unless the account's preview server hands them over. A
  /// tap's load goes to the row's list (`TimelineRowActions`).
  var network = ResolveNetwork(mobileData: false)
  /// Setting it is a network without a preview server.
  var mobileData: Bool {
    get { network.mobileData }
    set { network = ResolveNetwork(mobileData: newValue) }
  }
  var picturesWait: Bool { network.picturesWait }
  /// The account shown reads its own relays only: what was not found was asked nowhere else, and its place says so.
  var ownRelaysOnly = false

  private struct Picture: Hashable {
    let url: String
    let use: ImageUse
  }

  /// The pictures that could not be loaded, the linked pages that could not be read, the avatars that wait for a tap, and
  /// the people a relay has no profile of.
  private var failed: Set<Picture> = []
  private var unread: Set<String> = []
  private var held: Set<String> = []
  private var unknown: Set<PublicKey> = []

  func image(_ url: String, _ use: ImageUse) -> DecodedImage? { images?.image(url, use) }

  /// The picture a newer profile replaced, for as long as its own (`url`) may still come or waits for a tap.
  func formerImage(_ former: String?, before url: String?, _ use: ImageUse) -> DecodedImage? {
    guard let former, let url, isComing(url, use) || waitsForTap(url, use) else { return nil }
    return image(former, use)
  }

  /// Whether the picture is not there and only a tap brings it: pictures wait for one, or this one failed on mobile
  /// data, where nothing asks the picture's own site by itself.
  func waitsForTap(_ url: String, _ use: ImageUse) -> Bool {
    guard mobileData, image(url, use) == nil else { return false }
    return picturesWait || failed.contains(Picture(url: url, use: use))
  }

  /// Whether the picture is not there and may still come by itself: not one that could not be loaded.
  func isComing(_ url: String, _ use: ImageUse) -> Bool {
    images != nil && image(url, use) == nil && !waitsForTap(url, use) && !failed.contains(Picture(url: url, use: use))
      && HomeTimelineSource.isLoadable(url)
  }

  /// Whether only a tap brings what a linked page says of itself: as for a picture.
  func waitsForTap(page url: String) -> Bool {
    mobileData && (picturesWait || unread.contains(url)) && HomeTimelineSource.isLoadable(url)
  }

  /// Whether what a linked page says of itself may still come by itself: not of one that could not be read.
  func isComing(page url: String) -> Bool {
    images != nil && !waitsForTap(page: url) && !unread.contains(url) && HomeTimelineSource.isLoadable(url)
  }

  /// Whether a relay said that it has no profile of them, and none came since.
  func hasNoProfile(_ person: PublicKey) -> Bool { unknown.contains(person) }

  /// Whether somebody's planet stands for a picture that is not there: they have none, or it did not come. Not while it
  /// or their profile (`nil`) may still arrive.
  func standsIn(for person: PublicKey, _ profile: HomeProfile?) -> Bool {
    guard let profile, profile.isStored else { return unknown.contains(person) }
    guard let picture = profile.picture, HomeTimelineSource.isLoadable(picture) else { return true }
    return failed.contains(Picture(url: picture, use: .avatar)) || (picturesWait && held.contains(picture))
  }

  /// Whether the landscape on their planet stands for somebody's header image, as `standsIn(for:_:)` says it of the
  /// planet. Not while it waits for a tap: they have one.
  func landscapeStandsIn(for person: PublicKey, _ profile: HomeProfile?) -> Bool {
    guard let profile, profile.isStored else { return unknown.contains(person) }
    guard let banner = profile.banner, HomeTimelineSource.isLoadable(banner) else { return true }
    let use = ProfileHeader.bannerUse
    return failed.contains(Picture(url: banner, use: use)) && !waitsForTap(banner, use)
  }

  /// A picture's load ended. It may load later.
  func ended(_ url: String, _ use: ImageUse, _ outcome: ImageCache.Outcome) {
    let picture = Picture(url: url, use: use)
    let (fails, holds) = (outcome == .failed || outcome == .refused, outcome == .notCached)
    if failed.contains(picture) != fails { failed.formSymmetricDifference([picture]) }
    if use == .avatar, held.contains(url) != holds { held.formSymmetricDifference([url]) }
  }

  /// A linked page was read, or could not be. It may be later.
  func ended(page url: String, _ outcome: LinkPreviewLoader.Outcome) {
    if unread.contains(url) != (outcome == .failed) { unread.formSymmetricDifference([url]) }
  }

  /// Profiles were looked up. One not found may be found later, and one nobody answered about stays as it was.
  func lookedUp(_ result: ProfileLookupResult) {
    if !result.notFound.isSubset(of: unknown) { unknown.formUnion(result.notFound) }
    if !unknown.isDisjoint(with: result.found) { unknown.subtract(result.found) }
  }
}

extension ImageCache {
  /// Each use's thumbnail, sized for its largest box at a 3x display scale (the avatar and the emoji at the largest
  /// Dynamic Type sizes, a media box and a link preview's picture at the widest screen, a grid cell at the tallest: the
  /// left one of three, two thirds of the box's width), so one thumbnail serves every row.
  static let appPixelSizes: [ImageUse: Int] = [
    .avatar: 240, .emoji: 160, .media: 1320, .mediaCell: 880, .preview: 1320,
  ]

  /// The app's picture cache, over the app's one image loader.
  static let app = ImageCache.standard(
    loaders: (PublicImageLoader.app.loader, .originals), pixelSizes: appPixelSizes,
    // From the start: the first picture written would trim the others to a smaller limit.
    limits: StorageLimits.stored(in: .standard).pictures, ended: tellDisplay,
    arriving: { PictureArrivals.shared.hears(of: $0, $1) })

  /// How every load ended, for the rows.
  static let tellDisplay: @Sendable (String, ImageUse, Outcome) -> Void = { url, use, outcome in
    Task { @MainActor in ResolverDisplay.shared.ended(url, use, outcome) }
  }
}

extension LinkPreviewLoader {
  /// How every linked page ended, for the rows.
  static let tellDisplay: @Sendable (String, Outcome) -> Void = { url, outcome in
    Task { @MainActor in ResolverDisplay.shared.ended(page: url, outcome) }
  }
}

extension ResolverMemory {
  /// The app's NIP-05 verdicts and read link pages, kept across home timelines.
  static let app = ResolverMemory()
}
