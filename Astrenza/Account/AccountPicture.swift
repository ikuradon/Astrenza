import HTTPFetch
import HomeTimeline
import NostrKit
import Observation
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

/// The pictures of this device's accounts, read from the app's picture cache; on mobile data only what it holds (R7).
@MainActor @Observable
final class AccountPictures {
  private(set) var loaded: [String: DecodedImage] = [:]
  @ObservationIgnored private var loading: Set<String> = []

  /// Each on its own: a host that does not answer holds no other picture back.
  func load(_ urls: [String]) {
    for url in urls where loaded[url] == nil && loading.insert(url).inserted {
      Task {
        let mayDownload = !ResolverDisplay.shared.mobileData
        if await ImageCache.app.loadOutcome(url, .avatar, mayDownload: mayDownload) == .ready {
          loaded[url] = ImageCache.app.image(url, .avatar)
        }
        loading.remove(url)
      }
    }
  }
}

/// An account's picture, or the circle of its colour that stands for it everywhere.
struct AccountPicture: View {
  let entry: AccountListEntry
  let pictures: AccountPictures
  let size: CGFloat

  var body: some View {
    HomeAvatarCircle(
      author: entry.account, profile: HomeProfile(name: entry.name, picture: nil), picturesReady: 0, size: size
    )
    .overlay {
      if let picture = entry.picture.flatMap({ pictures.loaded[$0] }) {
        Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
      }
    }
    .clipShape(Circle())
  }
}

extension AccountListEntry {
  /// Its name on one line, else its short key.
  @MainActor var title: String {
    HomeProfile(name: name, picture: nil).name.map(NotSentSection.line) ?? HomeKeyLabel.short(account)
  }
}
