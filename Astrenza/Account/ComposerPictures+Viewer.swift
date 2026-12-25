import HTTPFetch
import HomeTimeline
import Pictures
import Resolvers
import SwiftUI

/// Looking at a picture before it is posted, in the app's one viewer.
extension ComposerPictures {
  /// The longest side a screen shows, in pixels.
  private static let viewedSide = 2_048

  /// What the viewer opens for a picture: all of its post, at that one. The viewer takes them from the memory of the
  /// app's pictures, under names that no server can have; they never go to its disk.
  func viewed(_ picture: DraftPicture) async -> MediaViewerItem? {
    let items = items(of: picture.post)
    guard let files = try? writer.pictures().files, let images = ResolverDisplay.shared.images else { return nil }
    for item in items where images.image(Self.name(of: item), .media) == nil {
      let (place, side) = (place, Self.viewedSide)
      let decoded = await Task.detached {
        (try? files.file(of: item, at: place)).flatMap { ImageThumbnail.decode($0, maximumPixelSize: side) }
      }.value
      if let decoded { images.keep(decoded, for: Self.name(of: item), .media) }
    }
    return MediaViewerItem(
      media: items.map {
        HomeMedia(url: Self.name(of: $0), isVideo: false, width: $0.width, height: $0.height, alt: $0.alt)
      }, tapped: items.firstIndex { $0.id == picture.id } ?? 0)
  }

  private static func name(of picture: DraftPicture) -> String { "draft:\(picture.sha256)" }
}
