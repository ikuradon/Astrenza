import HTTPFetch
import HomeTimeline
import NostrKit
import RelayPool
import ResolverCore
import Resolvers
import SwiftUI
import SyncCore
import TimelineSources

extension PublicImageLoader {
  /// The app's one image loader: one session for every image from a profile or a note (decision 0002, "Loads from
  /// untrusted URLs").
  static let app = PublicImageLoader(loader: PublicHTTPSLoader(userAgent: RelayPoolConfiguration(seed: 0).userAgent))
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
  /// Mobile data mode (R7): every picture shows only what the cache holds until a tap on its box (the avatar, the media
  /// box), and a link card's page waits for a tap on the card. A tap's load goes to the row's list
  /// (`TimelineRowActions`).
  var mobileData = false
  /// The account shown reads its own relays only: what was not found was asked nowhere else, and its place says so.
  var ownRelaysOnly = false

  /// The avatars that could not be loaded, those mobile data mode holds back, and the people a relay has no profile of.
  private var failed: Set<String> = []
  private var held: Set<String> = []
  private var unknown: Set<PublicKey> = []

  func image(_ url: String, _ use: ImageUse) -> DecodedImage? { images?.image(url, use) }

  /// Whether somebody's planet stands for a picture that is not there: they have none, or it did not come. Not while it
  /// or their profile (`nil`) may still arrive.
  func standsIn(for person: PublicKey, _ profile: HomeProfile?) -> Bool {
    guard let profile else { return unknown.contains(person) }
    guard let picture = profile.picture, HomeTimelineSource.isLoadable(picture) else { return true }
    return failed.contains(picture) || (mobileData && held.contains(picture))
  }

  /// An avatar's load ended. It may load later.
  func ended(avatar url: String, _ outcome: ImageCache.Outcome) {
    let (fails, holds) = (outcome == .failed || outcome == .refused, outcome == .notCached)
    if failed.contains(url) != fails { failed.formSymmetricDifference([url]) }
    if held.contains(url) != holds { held.formSymmetricDifference([url]) }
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
  static let app = ImageCache.standard(loader: PublicImageLoader.app.loader, pixelSizes: appPixelSizes) {
    url, use, outcome in
    guard use == .avatar else { return }
    Task { @MainActor in ResolverDisplay.shared.ended(avatar: url, outcome) }
  }
}

extension ResolverMemory {
  /// The app's NIP-05 verdicts and read link pages, kept across home timelines.
  static let app = ResolverMemory()
}
