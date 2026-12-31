import HTTPFetch
import HomeTimeline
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
  @ObservationIgnored private var loading: Set<String> = []
  /// The addresses in `loaded`, the first that came first.
  @ObservationIgnored private var order: [String] = []
  @ObservationIgnored private let most: Int

  /// `most`: for a long list whose rows ask for their pictures each time they come up. The first that came go then.
  init(atMost most: Int = .max) { self.most = most }

  /// Each on its own: a host that does not answer holds no other picture back. `route`: the one of the account whose
  /// screen shows them, or whose they are.
  func load(_ urls: [String], as use: ImageUse = .avatar, by route: PictureRoute?, mayDownload: Bool) {
    let images = ResolverDisplay.shared.images ?? .app
    for url in urls where loaded[url] == nil && loading.insert(url).inserted {
      Task {
        if await images.loadOutcome(url, use, by: route, mayDownload: mayDownload) == .ready {
          keep(images.image(url, use), for: url)
        }
        loading.remove(url)
      }
    }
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
          Text(verbatim: AccountPreview.shortKey(entry.account))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
        if !entry.canWrite { Text("Read-only").font(.caption).foregroundStyle(.secondary) }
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
