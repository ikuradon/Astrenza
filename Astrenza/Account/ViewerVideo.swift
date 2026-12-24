import AVFoundation
import HomeTimeline
import SwiftUI
import UIKit

/// The viewer's page of a video: until its first frame is there what the list shows of it, with a spinner once it was
/// asked for. A tap on it plays or pauses.
struct ViewerVideo: View {
  let media: HomeMedia
  let playback: VideoPlayback

  var body: some View {
    if playback.phase == .failed {
      VideoProblem(address: media.url)
    } else {
      ZStack {
        if let player = playback.player {
          VideoFrames(player: player) { [playback] in playback.showsFrame() }
        }
        if playback.phase != .open { still }
        if playback.phase == .opening || playback.isWaiting {
          ProgressView().controlSize(.large).tint(.white)
        } else if !playback.isPlaying {
          Image(systemName: "play.fill").font(.system(size: 28)).foregroundStyle(.white)
            .padding(20).background(ViewerButtonStyle.shade, in: Circle())
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .overlay {
        Button {
          playback.phase == .still ? playback.start() : playback.toggle()
        } label: {
          Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(media.spokenLabel)
        .accessibilityValue(playback.isPlaying ? "Playing" : "Paused")
        .accessibilityIdentifier("media.viewer.video")
      }
    }
  }

  @ViewBuilder private var still: some View {
    let shape = media.size.map { CGFloat($0.width) / CGFloat($0.height) } ?? 16 / 9
    Group {
      if let blurred = media.blurhash.flatMap(HomeMediaBlur.shared.placeholder) {
        Image(decorative: blurred, scale: 1).resizable().interpolation(.high)
      } else {
        Color.gray.opacity(0.35)
      }
    }
    .aspectRatio(shape, contentMode: .fit)
  }
}

/// Play and pause, the time with a slider to move in it, and the sound. Of a live stream only the first and the last.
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
        Text(verbatim: "\(time) / \(Self.text(length))").font(.footnote).monospacedDigit().lineLimit(1).fixedSize()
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
    // Its place is kept before there is something to control, so the video does not move when there is.
    .opacity(isOpen ? 1 : 0)
    .disabled(!isOpen)
    .accessibilityHidden(!isOpen)
  }

  /// `1:02:03`, or `2:03` for less than an hour.
  static func text(_ seconds: Double) -> String {
    let time = Duration.seconds(seconds.rounded(.down))
    return time.formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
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
