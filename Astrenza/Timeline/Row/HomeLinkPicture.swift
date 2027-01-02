import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import ResolverCore
import SwiftUI
import TimelineSources

/// A link card's picture at the card's width and `aspect` (hundredths; lower where pictures are chosen smaller), cropped
/// into that box, and until it is there its blurhash. While it waits for a tap, a button over it loads it (R7), an
/// overlay, so the box keeps its size.
struct HomeLinkPicture: View {
  let url: String
  let aspect: Int
  /// The post, not only what is drawn of it: a picture that became ready draws the card again
  /// (`HomeResolved.picturesReady`).
  let post: HomePost
  let open: () -> Void
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look

  var body: some View {
    let display = ResolverDisplay.shared
    let picture = display.image(url, .preview)
    Button(action: open) {
      Rectangle()
        .fill(.standIn)
        .aspectRatio(CGFloat(aspect) / 100 / look.pictures.scale, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay {
          ComingPicture(
            url: url, use: .preview, isThere: picture != nil, isComing: display.isComing(url, .preview),
            isOnPicture: post.linkPictureBlurhash != nil
          ) {
            if let picture { Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill() }
          } standIn: {
            HomeBlurredPicture(
              blurhash: post.linkPictureBlurhash,
              size: post.resolved.linkPreview?.imageSize ?? post.resolved.linkPictureSize)
          }
          .id(url)
        }
        .clipped()
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // The card's lines are the same button for VoiceOver.
    .accessibilityHidden(true)
    .overlay {
      if display.waitsForTap(url, .preview), HomeTimelineSource.isLoadable(url) {
        Button {
          actions.perform(.load(.image(url, .preview)))
        } label: {
          Label("Load", systemImage: "arrow.down.circle").font(.role(.detail)).lineLimit(1)
        }
        .buttonStyle(.borderedProminent).tint(.overPicture)
      }
    }
  }
}
