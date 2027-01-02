import HomeTimeline
import SwiftUI
import TimelineSources
import UIKit

/// What the app shows full screen, if anything: opened by a media box's tap (`TimelineOpenMedia`), paged and closed by a
/// finger or the viewer's buttons. A video plays from the tap on its play mark; one that was paged to, or opened from
/// "+N", waits for a tap of its own.
@MainActor @Observable
final class MediaViewerPresenter {
  private(set) var item: MediaViewerItem?
  /// The shown video's; nil: a picture.
  private(set) var playback: VideoPlayback?
  /// It closes: nothing plays any more, and its picture is on its way back.
  private(set) var isLeaving = false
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

  func page(to index: Int) {
    if let item, item.index != index { page(by: index - item.index) }
  }

  /// `close()` ends it, once the picture is back.
  func leave() {
    guard item != nil else { return }
    playback?.stop()
    isLeaving = true
  }

  func close() { show(nil) }

  func appLeftTheScreen() { playback?.interrupt() }

  private func show(_ item: MediaViewerItem?) {
    playback?.stop()
    playback = item.flatMap { $0.shown.isVideo ? VideoPlayback($0.shown.url, parts: videos) : nil }
    MediaBoxes.shared.giveBack()
    if let item { MediaBoxes.shared.lend(item) }
    isLeaving = false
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
      // How it comes and goes is the stage's (`ViewerStageView`).
      if let item = presenter.item {
        MediaViewer(item: item, playback: presenter.playback, presenter: presenter)
      } else {
        PictureSign()
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { presenter.appLeftTheScreen() }
    }
    // The account's screens are left with it open.
    .onDisappear { presenter.close() }
  }
}

/// A post's pictures and videos, one at a time over the whole screen (`ViewerStage`), and what lies over them: the close
/// button, previous and next when there are several, a video's controls, and the `imeta alt` of the shown one. All of it
/// comes and goes with a tap and is not there at first, so nothing covers the picture that nobody asked for. Who does
/// not see where to tap has it always.
private struct MediaViewer: View {
  let item: MediaViewerItem
  let playback: VideoPlayback?
  let presenter: MediaViewerPresenter
  @State private var wantsButtons = false
  @State private var dragging: ViewerDrag?
  /// Why the original of a picture is not there, by its address.
  @State private var problems: [String: OriginalProblem] = [:]
  @Environment(\.verticalSizeClass) private var height
  @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

  private var isWide: Bool { height == .compact }
  private var hasPages: Bool { item.media.count > 1 }

  private var showsButtons: Bool {
    if presenter.isLeaving || dragging == .close { return false }
    return wantsButtons || hasVoiceOver || hasSwitchControl || playback?.phase == .failed
  }

  var body: some View {
    GeometryReader { screen in
      ViewerStage(
        item: item, playback: playback, room: Self.room(screen.safeAreaInsets), showsButtons: showsButtons,
        isLeaving: presenter.isLeaving, tell: heard
      )
      .ignoresSafeArea()
      Group {
        if showsButtons { buttons(altHeight: screen.size.height / 3) }
        if dragging == .time, let playback { MovedTime(playback: playback) }
      }
      .frame(width: screen.size.width, height: screen.size.height)
      .transition(.opacity)
      // VoiceOver is at nothing but this screen.
      PictureSign()
    }
    .animation(.easeInOut(duration: 0.15), value: showsButtons)
    .buttonStyle(ViewerButtonStyle())
    .foregroundStyle(.white)
    // Black in the light too, and what the system draws on it goes by that.
    .environment(\.colorScheme, .dark)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { presenter.leave() }
    .accessibilityIdentifier("media.viewer")
  }

  /// The same at the top and the bottom, and on both sides: the picture stands in the middle of the screen.
  private static func room(_ edges: EdgeInsets) -> UIEdgeInsets {
    let (across, down) = (max(edges.leading, edges.trailing), max(edges.top, edges.bottom))
    return UIEdgeInsets(top: down, left: across, bottom: down, right: across)
  }

  private func heard(_ event: ViewerStageView.Event) {
    switch event {
    case .tapped: wantsButtons.toggle()
    case .paged(let index): presenter.page(to: index)
    case .dragging(let drag): dragging = drag
    case .closes: presenter.leave()
    case .left: presenter.close()
    case .original(let address, let problem):
      // It is said once, with the buttons, which a tap puts away again. One that did not come is said when they are
      // there: without a network that is every picture, and what the list had of it shows.
      if problem == .tooLarge, problems[address] == nil { wantsButtons = true }
      problems[address] = problem
    }
  }

  /// On a wide screen the buttons to the other pages stand at the sides, for the picture needs the height.
  @ViewBuilder private func buttons(altHeight: CGFloat) -> some View {
    if isWide {
      HStack(spacing: 8) {
        (hasPages ? previousButton : nil).frame(width: ViewerButtonStyle.side)
        VStack {
          Spacer()
          bottom(altHeight: altHeight)
        }
        ZStack {
          closeButton.frame(maxHeight: .infinity, alignment: .top)
          if hasPages {
            nextButton
            pageNumber.frame(maxHeight: .infinity, alignment: .bottom)
          }
        }
        .frame(width: ViewerButtonStyle.side)
      }
      .padding(.vertical, 8)
    } else {
      VStack(spacing: 8) {
        closeButton.frame(maxWidth: .infinity, alignment: .trailing)
        Spacer()
        bottom(altHeight: altHeight)
        if hasPages {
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
  }

  @ViewBuilder private func bottom(altHeight: CGFloat) -> some View {
    if let problem = problems[item.shown.url] {
      OriginalProblemView(problem: problem, address: item.shown.url)
        .font(.subheadline)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(ViewerButtonStyle.shade, in: RoundedRectangle(cornerRadius: 12))
    }
    if let alt = item.shown.alt { ViewerAltText(text: alt, height: altHeight) { wantsButtons = false } }
    if let playback { VideoControls(playback: playback) }
  }

  private var closeButton: some View {
    Button("Close", systemImage: "xmark") { presenter.leave() }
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
