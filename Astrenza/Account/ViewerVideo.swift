import AVFoundation
import HomeTimeline
import ResolverCore
import SwiftUI
import UIKit

/// The viewer's page of a video: until its first frame is there what the list shows of it, with the planet once it was
/// asked for. It is only drawn: what a finger does on it is the stage's (`ViewerStageView`).
struct ViewerVideo: View {
  let media: HomeMedia
  /// `nil` on the pages beside the one on the screen.
  let playback: VideoPlayback?
  let room: EdgeInsets
  /// The viewer's buttons are there, and with them the play mark of a video that was stopped.
  let showsButtons: Bool
  let toggleButtons: @MainActor () -> Void
  @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

  /// How far from its middle a tap is still one on the play mark.
  static let markReach: CGFloat = 44

  var body: some View {
    Group {
      if playback?.phase == .failed {
        VideoProblem(address: media.url)
      } else {
        ZStack {
          if let player = playback?.player {
            VideoFrames(player: player) { [playback] in playback?.showsFrame() }
              .id(ObjectIdentifier(player))
          }
          if playback?.phase != .open { still }
          if isLoading {
            LoadingPlanet(isOnPicture: true)
          } else if showsMark {
            Image(systemName: "play.fill").font(.system(size: 28)).foregroundStyle(.white)
              .padding(20).background(ViewerButtonStyle.shade, in: Circle())
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(media.spokenLabel)
        .accessibilityValue(isLoading ? "Loading" : playback?.isPlaying == true ? "Playing" : "Paused")
        .accessibilityAction { playback?.phase == .still ? playback?.start() : playback?.toggle() }
        // For Voice Control and Full Keyboard Access: with these two the buttons are always there (`MediaViewer`).
        .accessibilityActions {
          if !hasVoiceOver, !hasSwitchControl { Button("Show or hide the buttons", action: toggleButtons) }
        }
        .accessibilityIdentifier("media.viewer.video")
      }
    }
    .padding(room)
  }

  private var isLoading: Bool { playback?.phase == .opening || playback?.isWaiting == true }

  private var showsMark: Bool {
    guard let playback, playback.phase != .still else { return true }
    return showsButtons && !playback.isPlaying && !playback.isMoving
  }

  @ViewBuilder private var still: some View {
    Group {
      if let blurred = media.blurhash.flatMap(HomeMediaBlur.shared.placeholder) {
        Image(decorative: blurred, scale: 1).resizable().interpolation(.high)
      } else {
        Color.gray.opacity(0.35)
      }
    }
    .aspectRatio(media.shape ?? Self.usualShape, contentMode: .fit)
  }

  /// A video's width by its height where nobody said it.
  static let usualShape: CGFloat = 16 / 9
}

/// Play and pause, the time with a slider to move in it, and the sound. Of a live stream only the first and the last. On
/// a plate, for the frames may lie under it; a finger that misses the slider by a little does not turn the page.
struct VideoControls: View {
  let playback: VideoPlayback

  var body: some View {
    let isOpen = playback.phase == .open
    HStack(spacing: 8) {
      Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
        playback.toggle()
      }
      .accessibilityIdentifier("media.viewer.play")
      if let length = playback.length {
        let time = Self.text(playback.time)
        Slider(
          value: Binding {
            playback.time
          } set: {
            playback.move(to: $0)
          }, in: 0...length
        ) {
          Text("Time")
        } onEditingChanged: { moves in
          moves ? playback.beginMove() : playback.endMove()
        }
        .tint(.white)
        .accessibilityValue("\(time) of \(Self.text(length))")
        Text(verbatim: Self.text(of: playback)).font(.footnote).monospacedDigit().lineLimit(1).fixedSize()
          .dynamicTypeSize(...ViewerButtonStyle.largestText)
          .accessibilityIdentifier("media.viewer.time")
      } else {
        Spacer()
      }
      if playback.hasSound {
        Button(
          playback.isMuted ? "Unmute" : "Mute",
          systemImage: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        ) {
          playback.toggleMute()
        }
        .accessibilityIdentifier("media.viewer.mute")
      }
    }
    .padding(.horizontal, 4)
    .background(ViewerButtonStyle.shade, in: RoundedRectangle(cornerRadius: ViewerButtonStyle.side / 2))
    .contentShape(Rectangle())
    // Its place is kept before there is something to control, so nothing moves when there is.
    .opacity(isOpen ? 1 : 0)
    .disabled(!isOpen)
    .accessibilityHidden(!isOpen)
  }

  /// The time a finger is moving it to, and the length.
  static func text(of playback: VideoPlayback) -> String {
    "\(text(playback.time)) / \(text(playback.length ?? 0))"
  }

  /// `1:02:03`, or `2:03` for less than an hour.
  static func text(_ seconds: Double) -> String {
    let time = Duration.seconds(seconds.rounded(.down))
    return time.formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
  }
}

/// Where a finger on the video itself moves it to: large, and at the top, for the finger and the hand are below it.
struct MovedTime: View {
  let playback: VideoPlayback

  var body: some View {
    Text(verbatim: VideoControls.text(of: playback)).font(.title2.weight(.semibold)).monospacedDigit()
      .lineLimit(1).fixedSize()
      .dynamicTypeSize(...ViewerButtonStyle.largestText)
      .padding(.horizontal, 16).padding(.vertical, 8)
      .background(ViewerButtonStyle.shade, in: Capsule())
      .frame(maxHeight: .infinity, alignment: .top)
      .padding(.top, 8)
      .allowsHitTesting(false)
  }
}

/// What stands for a video that cannot be played here. The browser may have what it takes.
private struct VideoProblem: View {
  let address: String
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "video.slash").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
      Text("This video can't be played here.").multilineTextAlignment(.center)
        .accessibilityIdentifier("media.viewer.problem")
      if let url = URL(string: address), case .web? = HomeTextLink(url) {
        Button("Open in browser") { openURL(url) }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("media.viewer.browser")
      }
    }
    .padding()
  }
}

/// The player's frames, fit to the view (decision 0009: no controls of AVKit's). It takes no touches.
private struct VideoFrames: UIViewRepresentable {
  let player: AVPlayer
  /// The first frame is on the screen.
  let isReady: @MainActor @Sendable () -> Void

  func makeUIView(context: Context) -> VideoFramesView {
    let view = VideoFramesView()
    view.isUserInteractionEnabled = false
    view.show(player, isReady: isReady)
    return view
  }

  func updateUIView(_ view: VideoFramesView, context: Context) {}
}

private final class VideoFramesView: UIView {
  private var watch: NSKeyValueObservation?

  override static var layerClass: AnyClass { AVPlayerLayer.self }

  func show(_ player: AVPlayer, isReady: @escaping @MainActor @Sendable () -> Void) {
    guard let layer = layer as? AVPlayerLayer else { return }
    layer.videoGravity = .resizeAspect
    watch = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
      if change.newValue == true { Task { @MainActor in isReady() } }
    }
    layer.player = player
  }
}
