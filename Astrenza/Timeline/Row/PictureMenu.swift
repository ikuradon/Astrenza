import HomeTimeline
import ResolverCore
import TimelineSources
import UIKit

/// A picture of a post under the finger, as its row draws it.
struct PressedPicture: Hashable {
  let address: String
  /// What opens it in full screen, without what the post knows of its pictures.
  let item: MediaViewerItem
  let post: HomePost
  /// The pictures of its post that wait for a tap, when this is one of them: a tap loads them and opens nothing.
  let waiting: [ResolveJob]
}

extension HomeMedia {
  /// The address a picture can be kept from; nil for a video, and for what has none or is not to be asked for.
  var pictureAddress: String? { !isVideo && HomeTimelineSource.isLoadable(url) ? url : nil }
}

extension PostMenuItem {
  /// What a long press on a picture offers, in a row and in full screen (docs/spec.md, "Long press").
  @MainActor static func picture(_ address: String, keeper: PictureKeeper = .shared) -> [[PostMenuItem]] {
    func item(_ title: String, _ symbol: String, _ use: PictureKeeper.Use) -> PostMenuItem {
      PostMenuItem(title: title, symbol: symbol) { keeper.take(address, for: use) }
    }
    return [
      [
        item(String(localized: "Copy"), "doc.on.doc", .copy),
        item(String(localized: "Save to Photos"), "square.and.arrow.down", .photos),
        item(String(localized: "Save to Files"), "folder", .files),
      ],
      [
        PostMenuItem(title: String(localized: "Copy address"), symbol: "link") {
          UIPasteboard.general.string = address
        },
        item(String(localized: "Share"), "square.and.arrow.up", .share),
      ],
    ]
  }

  /// The same for VoiceOver, where nobody can press long on one of several things that lie over each other.
  @MainActor static func spokenActions(_ groups: [[PostMenuItem]]) -> [UIAccessibilityCustomAction] {
    groups.joined().map { item in
      UIAccessibilityCustomAction(name: item.title) { _ in
        item.perform()
        return true
      }
    }
  }
}
