import AstrenzaCore
import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import MediaServerCore
import NostrKit
import Observation
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

extension EnvironmentValues {
  /// How the pictures of the account shown come to this phone, for the screens that load one themselves
  /// (docs/spec.md, "Preview server"). Nil: from their own sites.
  @Entry var pictureRoute: PictureRoute?
}

/// The pictures of this device's accounts, read from the app's picture cache; while pictures wait for a tap, only what
/// it holds (R7).
@MainActor @Observable
final class AccountPictures {
  private(set) var loaded: [String: DecodedImage] = [:]
  /// The planets of accounts without a picture, drawn ahead: a menu shows an image as it is, and none that comes later.
  private(set) var planets: [PublicKey: DecodedImage] = [:]
  /// How many came so far: see `HomeAvatarCircle.picturesReady`.
  private(set) var ready = 0
  /// Accounts added while the app runs: their profile may still be on its way.
  @ObservationIgnored private var added: Set<PublicKey> = []
  @ObservationIgnored private(set) var loading: Set<String> = []
  /// What did not come, and where it was asked for. As in every list it is asked for there again after a while, or never
  /// when it cannot come (`ResolveScheduler`): the rows of a list ask each time they come up.
  private struct Missed {
    let sources: [PictureLoading.Source]
    /// Nil: never.
    let until: ContinuousClock.Instant?
  }

  @ObservationIgnored private var missed: [String: Missed] = [:]
  /// The addresses in `loaded`, the first that came first.
  @ObservationIgnored private var order: [String] = []
  @ObservationIgnored private let most: Int
  /// Nil: the app's.
  @ObservationIgnored private let images: ImageCache?
  @ObservationIgnored private let now: () -> ContinuousClock.Instant

  /// `most`: for a long list whose rows ask for their pictures each time they come up. The first that came go then.
  init(
    atMost most: Int = .max, from images: ImageCache? = nil,
    now: @escaping () -> ContinuousClock.Instant = { .now }
  ) {
    (self.most, self.images, self.now) = (most, images, now)
  }

  /// Each on its own: a host that does not answer holds no other picture back. `route`: the one of the account whose
  /// screen shows them, or whose they are.
  func load(_ urls: [String], as use: ImageUse = .avatar, by route: PictureRoute?, mayDownload: Bool) {
    let images = images ?? ResolverDisplay.shared.images ?? .app
    let sources = mayDownload ? route?.status.loading.byItself ?? [.site] : []
    for url in urls where loaded[url] == nil && !waits(url, for: sources) && loading.insert(url).inserted {
      Task {
        switch await images.loadOutcome(url, use, by: route, mayDownload: mayDownload) {
        case .ready:
          missed[url] = nil
          keep(images.image(url, use), for: url)
        case .failed: missed[url] = Missed(sources: sources, until: now() + Self.retryAfterFailure)
        case .refused: missed[url] = Missed(sources: sources, until: nil)
        case .notCached: break
        }
        loading.remove(url)
      }
    }
  }

  /// Each as what it is for (`CustomEmoji.use`).
  func load(_ emoji: [CustomEmoji], by route: PictureRoute?, mayDownload: Bool) {
    for emoji in emoji { load([emoji.imageURL], as: emoji.use, by: route, mayDownload: mayDownload) }
  }

  private static let retryAfterFailure = Duration.milliseconds(
    ResolveScheduler.Config().retryAfterFailure.milliseconds)

  private func waits(_ url: String, for sources: [PictureLoading.Source]) -> Bool {
    guard let last = missed[url], last.sources == sources else { return false }
    return last.until.map { now() < $0 } ?? true
  }

  private func keep(_ picture: DecodedImage?, for url: String) {
    guard let picture else { return }
    loaded[url] = picture
    order.append(url)
    if order.count > most { loaded[order.removeFirst()] = nil }
    ready += 1
  }

  func drawPlanets(of accounts: [PublicKey]) {
    for account in accounts where planets[account] == nil {
      Task {
        planets[account] = await ImageCache.app.drawPlanet(of: account)
        ready += 1
      }
    }
  }

  func added(_ account: PublicKey) { added.insert(account) }

  /// What the circle of `entry` draws from: `nil` while its profile may still come.
  func profile(of entry: AccountListEntry) -> HomeProfile? {
    let isKnown = entry.name != nil || entry.picture != nil || !added.contains(entry.account)
    return isKnown ? HomeProfile(name: entry.name, picture: entry.picture) : nil
  }
}

/// An account's picture, or what stands for it everywhere (`HomeAvatarCircle`).
struct AccountPicture: View {
  let entry: AccountListEntry
  let pictures: AccountPictures
  let size: CGFloat
  /// For one that is drawn where `pictures` is not observed.
  var picturesReady = 0

  var body: some View {
    HomeAvatarCircle(
      author: entry.account, profile: pictures.profile(of: entry), picturesReady: picturesReady, size: size,
      pictures: pictures)
  }
}

/// Somebody's avatar on a sheet: no list's resolvers load its picture there, and the cache may have dropped it since a
/// list or the account menu did, so it loads it itself.
struct SheetAvatar: View {
  let author: PublicKey
  let profile: HomeProfile?
  let size: CGFloat
  @State private var pictures = AccountPictures()
  @Environment(\.pictureRoute) private var route

  private struct Wanted: Hashable {
    let picture: String?
    let mayDownload: Bool
  }

  var body: some View {
    let wanted = Wanted(picture: profile?.picture, mayDownload: !ResolverDisplay.shared.picturesWait)
    HomeAvatarCircle(author: author, profile: profile, picturesReady: pictures.ready, size: size, pictures: pictures)
      .task(id: wanted) {
        if let picture = wanted.picture { pictures.load([picture], by: route, mayDownload: wanted.mayDownload) }
      }
  }
}

/// An account of this device as a row shows it: its picture, its name, and its key under the name.
struct AccountLabel: View {
  let entry: AccountListEntry
  let pictures: AccountPictures
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    HStack(spacing: 12) {
      AccountPicture(entry: entry, pictures: pictures, size: size)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: entry.title).lineLimit(1)
        // Without a name the title is the key already.
        if entry.shownName != nil {
          Text(verbatim: HomeKeyLabel.short(entry.account))
            .font(.role(.key))
            .foregroundStyle(.textSecondary)
        }
        if !entry.canWrite { Text("Read-only").font(.role(.note)).foregroundStyle(.textSecondary) }
      }
    }
  }
}

extension AccountListEntry {
  /// Its name on one line; nil without one that shows.
  @MainActor var shownName: String? { HomeProfile(name: name, picture: nil).name.map(NotSentSection.line) }

  /// Its name, else its short key.
  @MainActor var title: String { shownName ?? HomeKeyLabel.short(account) }
}
