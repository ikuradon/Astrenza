import HTTPFetch
import HomeTimeline
import Pictures

/// Looking at a picture before it is posted, in the app's one viewer.
extension ComposerPictures {
  /// What the viewer opens for a picture: all of its post, at that one. It gets the pictures themselves. They are at no
  /// address yet, and in the memory of the lists' pictures they would drive out those, or be driven out while they show.
  func viewed(_ picture: DraftPicture) async -> MediaViewerItem? {
    let items = items(of: picture.post)
    guard let tapped = items.firstIndex(where: { $0.id == picture.id }), let files = try? writer.pictures().files
    else { return nil }
    let place = place
    let drafted = await Task.detached {
      items.map { item in
        (try? files.file(of: item, at: place)).flatMap {
          ImageThumbnail.decode($0, maximumPixelSize: PreparedPicture.longestSide)
        }
      }
    }.value
    return MediaViewerItem(
      media: items.map { HomeMedia(url: "", isVideo: false, width: $0.width, height: $0.height, alt: $0.alt) },
      tapped: tapped, drafted: drafted)
  }
}
