import SwiftUI
import TimelineSources

/// What the app shows full screen, if anything: opened by a media box's tap (`TimelineOpenMedia`), paged and closed by
/// the viewer's buttons. A video plays from the tap on its play mark; one that was paged to, or opened from "+N", waits
/// for a tap of its own.
@MainActor @Observable
final class MediaViewerPresenter {
  private(set) var item: MediaViewerItem?
  /// The shown video's; nil: a picture.
  private(set) var playback: VideoPlayback?
  @ObservationIgnored private let videos: VideoParts

  init(videos: VideoParts) {
    self.videos = videos
  }

  func open(_ item: MediaViewerItem) {
    show(item)
    if item.plays { playback?.start() }
  }

  func page(by step: Int) {
    if let next = item?.paged(by: step) { show(next) }
  }

  func close() { show(nil) }

  func appLeftTheScreen() { playback?.interrupt() }

  private func show(_ item: MediaViewerItem?) {
    playback?.stop()
    playback = item.flatMap { $0.shown.isVideo ? VideoPlayback($0.shown.url, parts: videos) : nil }
    self.item = item
  }
}

/// The full-screen viewer, an overlay above the account's tabs (decision 0002, "Media viewer"). Not a
/// `fullScreenCover`: a cover can take the screen under it out of the window, so Home would get `onDisappear`, which
/// stops its timeline's source, saves the reading position and lets a waiting discovery swap rebuild the timeline.
/// Under the overlay the list stays mounted with its frames and rules running, and opening or closing the viewer sends
/// nothing to its source, so no batch and no change of anchor. Only this view reads the presenter, so the tabs and the list
/// are not drawn again when it opens or closes.
struct MediaViewerOverlay: View {
  let presenter: MediaViewerPresenter
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    ZStack {
      CoveredLists(areCovered: presenter.item != nil)
        .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
      if let item = presenter.item {
        MediaViewer(item: item, playback: presenter.playback, presenter: presenter)
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: presenter.item == nil)
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { presenter.appLeftTheScreen() }
    }
    // The account's screens are left with it open.
    .onDisappear { presenter.close() }
  }
}

/// A post's pictures and videos fit to the screen, one at a time: a close button, previous and next buttons when there
/// are several (no paging view: its pan would take an enlarged picture's), and the `imeta alt` of the shown one. On a
/// wide screen the buttons stand beside the picture, which needs the height.
private struct MediaViewer: View {
  let item: MediaViewerItem
  let playback: VideoPlayback?
  let presenter: MediaViewerPresenter
  @Environment(\.verticalSizeClass) private var height
  @Environment(\.dynamicTypeSize) private var textSize

  private var isWide: Bool { height == .compact }
  private var hasPages: Bool { item.media.count > 1 }

  var body: some View {
    page
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      // A fresh one for each page: it starts whole.
      .id(item.index)
      .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
      .safeAreaInset(edge: .top, spacing: 0) {
        if !isWide { closeButton.frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 12) }
      }
      .safeAreaInset(edge: .leading, spacing: 0) {
        if isWide { (hasPages ? previousButton : nil).frame(width: ViewerButtonStyle.side) }
      }
      .safeAreaInset(edge: .trailing, spacing: 0) {
        if isWide {
          ZStack {
            closeButton.frame(maxHeight: .infinity, alignment: .top)
            if hasPages {
              nextButton
              pageNumber.frame(maxHeight: .infinity, alignment: .bottom)
            }
          }
          .padding(.vertical, 8)
          .frame(width: ViewerButtonStyle.side)
        }
      }
      .buttonStyle(ViewerButtonStyle())
      .foregroundStyle(.white)
      .background(Color.black.ignoresSafeArea())
      // Black in the light too, and what the system draws on it goes by that.
      .environment(\.colorScheme, .dark)
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { presenter.close() }
      .accessibilityIdentifier("media.viewer")
  }

  @ViewBuilder private var page: some View {
    if let playback {
      ViewerVideo(media: item.shown, playback: playback)
    } else {
      ViewerPicture(media: item.shown)
    }
  }

  private var bottom: some View {
    VStack(spacing: 8) {
      if let alt = item.shown.alt {
        Text(verbatim: alt).font(.footnote)
          .lineLimit(isWide ? 2 : textSize.isAccessibilitySize ? 4 : 8)
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(ViewerButtonStyle.shade, in: RoundedRectangle(cornerRadius: 8))
          .frame(maxWidth: .infinity, alignment: .leading)
          // An enlarged picture lies under it, and takes the finger.
          .allowsHitTesting(false)
      }
      if let playback { VideoControls(playback: playback) }
      if hasPages, !isWide {
        HStack {
          previousButton
          Spacer()
          pageNumber
          Spacer()
          nextButton
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 8)
  }

  private var closeButton: some View {
    Button("Close", systemImage: "xmark") { presenter.close() }
      .accessibilityIdentifier("media.viewer.close")
  }

  private var previousButton: some View {
    Button("Previous", systemImage: "chevron.left") { presenter.page(by: -1) }
      .disabled(!item.hasPrevious)
      .accessibilityIdentifier("media.viewer.previous")
  }

  private var nextButton: some View {
    Button("Next", systemImage: "chevron.right") { presenter.page(by: 1) }
      .disabled(!item.hasNext)
      .accessibilityIdentifier("media.viewer.next")
  }

  private var pageNumber: some View {
    Text(verbatim: "\(item.index + 1) / \(item.media.count)").font(.footnote).monospacedDigit().lineLimit(1).fixedSize()
      .dynamicTypeSize(...ViewerButtonStyle.largestText)
      .padding(.horizontal, 8).padding(.vertical, 4)
      .background(ViewerButtonStyle.shade, in: Capsule())
      .allowsHitTesting(false)
      .accessibilityIdentifier("media.viewer.page")
  }
}

/// A symbol on a dark disc: an enlarged picture of any colours can lie under it. Its size does not follow the text's,
/// which would leave no room for what is shown.
struct ViewerButtonStyle: ButtonStyle {
  static let side: CGFloat = 44
  static let shade = Color.black.opacity(0.55)
  static let largestText = DynamicTypeSize.accessibility1
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .labelStyle(.iconOnly)
      .font(.system(size: 18, weight: .semibold))
      .frame(width: Self.side, height: Self.side)
      .background(Self.shade, in: Circle())
      .contentShape(Circle())
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
  }
}
