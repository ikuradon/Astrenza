import HTTPFetch
import Observation
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

/// The picture the app shows full screen, if any: set by a media box's tap (`TimelineOpenMedia`), cleared by the
/// viewer's close button.
@MainActor @Observable
final class MediaViewerPresenter {
  var item: MediaViewerItem?
}

/// The full-screen viewer, an overlay above the account's tabs (decision 0002, "Media viewer"). Not a
/// `fullScreenCover`: a cover can take the screen under it out of the window, so Home would get `onDisappear`, which
/// stops its timeline's source, saves the reading position and lets a waiting discovery swap rebuild the timeline.
/// Under the overlay the list stays mounted with its frames and rules running, and opening or closing the viewer sends
/// nothing to its source, so no batch and no change of anchor. Only this view reads the presenter, so the tabs and the list
/// are not drawn again when it opens or closes.
struct MediaViewerOverlay: View {
  let presenter: MediaViewerPresenter

  var body: some View {
    ZStack {
      if let item = presenter.item {
        MediaViewer(item: item) { presenter.item = nil }
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: presenter.item)
  }
}

/// A post's pictures fit to the screen, one at a time: a close button, previous and next buttons when there are
/// several (no paging view: it brings a pan of its own), and the picture's `imeta alt` below it. No zoom. It shows the
/// best thumbnail in memory at once (the box's, else the cell's) and asks the app's picture cache for the box's
/// thumbnail directly, through the public loader, outside the list's resolvers, so nothing reaches the timeline. The
/// tap that opened it allows that download in mobile data mode too: the user asked for this picture. Then the picture
/// itself, decoded larger from the file that is on the disk by now, takes the thumbnail's place.
private struct MediaViewer: View {
  @State var item: MediaViewerItem
  let close: () -> Void
  @State private var loaded = MediaViewerLoaded()

  var body: some View {
    let display = ResolverDisplay.shared
    let url = item.url
    let picture = loaded.image(url) ?? display.image(url, .media) ?? display.image(url, .mediaCell)
    ZStack {
      Color.black.ignoresSafeArea()
      VStack(spacing: 12) {
        HStack {
          Spacer()
          Button(action: close) {
            Image(systemName: "xmark").font(.title3.weight(.semibold)).foregroundStyle(.white).padding(8)
          }
          .accessibilityLabel("Close")
          .accessibilityIdentifier("media.viewer.close")
        }
        Spacer(minLength: 0)
        Group {
          if let picture {
            // The source's shape, not the decode's, whose sides are rounded: a sharper one does not move it.
            Image(decorative: picture.cgImage, scale: 1).resizable()
              .aspectRatio(CGSize(width: picture.sourceWidth, height: picture.sourceHeight), contentMode: .fit)
          } else {
            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(item.alt ?? "Picture")
        Spacer(minLength: 0)
        if let alt = item.alt {
          Text(verbatim: alt).font(.footnote).foregroundStyle(.white).lineLimit(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if item.pictures.count > 1 {
          HStack {
            Button {
              item.index -= 1
            } label: {
              Image(systemName: "chevron.left").padding(8)
            }
            .disabled(item.index == 0)
            .accessibilityLabel("Previous picture")
            Spacer()
            Text(verbatim: "\(item.index + 1) / \(item.pictures.count)").font(.footnote).monospacedDigit()
            Spacer()
            Button {
              item.index += 1
            } label: {
              Image(systemName: "chevron.right").padding(8)
            }
            .disabled(item.index == item.pictures.count - 1)
            .accessibilityLabel("Next picture")
          }
          .foregroundStyle(.white)
        }
      }
      .padding()
    }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityIdentifier("media.viewer")
    .task(id: url) {
      loaded.show(url)
      await load(url)
    }
  }

  /// The box's thumbnail of `url`, when memory does not hold it: through the app's picture cache, so through the
  /// public loader. Then the sharp picture, unless the thumbnail is as sharp.
  private func load(_ url: String) async {
    guard HomeTimelineSource.isLoadable(url), let images = ResolverDisplay.shared.images else { return }
    if images.image(url, .media) == nil {
      guard await images.load(url, .media), let image = images.image(url, .media) else { return }
      loaded.finished(url, image)
    }
    guard images.image(url, .media)?.isWhole != true, let image = await images.full(url) else { return }
    loaded.finished(url, image)
  }
}

/// The one picture the viewer holds itself: the shown one's, once a load of it ends, a sharper one in its place. Paging
/// drops it, and a load that ends after its picture was paged away is dropped too (a task's cancel does not stop a
/// download), so paging through a post's pictures never piles them up: the app's picture cache keeps the others within
/// its budget.
struct MediaViewerLoaded {
  private(set) var url: String?
  private var picture: DecodedImage?

  /// The pictures it holds: at most one.
  var count: Int { picture == nil ? 0 : 1 }
  var isEmpty: Bool { picture == nil }

  func image(_ url: String) -> DecodedImage? {
    url == self.url ? picture : nil
  }

  /// `url` is shown now.
  mutating func show(_ url: String) {
    guard url != self.url else { return }
    self.url = url
    picture = nil
  }

  /// The load of `url` ended with `image`: kept while `url` is shown.
  mutating func finished(_ url: String, _ image: DecodedImage) {
    guard url == self.url else { return }
    picture = image
  }
}
