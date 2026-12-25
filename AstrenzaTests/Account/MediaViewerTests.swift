import AVFoundation
import HomeTimeline
import Synchronization
import Testing

@testable import Astrenza

/// The full-screen viewer's pages and what becomes of a video when its page is left (docs/spec.md, "A post in a list"),
/// with the fixture's clip: no network.
@MainActor
@Suite(.hangCap)
struct MediaViewerTests {
  /// What the videos asked for: files by their addresses, and the phone's sound.
  final class Asked: Sendable {
    let files = Mutex<[String]>([])
    let sound = Mutex<[VideoSound]>([])

    /// `held` keeps the files back until it ends.
    func parts(held: Task<Void, Never>? = nil) -> VideoParts {
      VideoParts(
        asset: { url in
          self.files.withLock { $0.append(url.lastPathComponent) }
          await held?.value
          return await FixtureVideos.parts.asset(url)
        },
        sound: { use, done in
          self.sound.withLock { $0.append(use) }
          done()
        })
    }
  }

  static let host = "https://media.example.com/"

  static func media(_ names: String...) -> [HomeMedia] {
    names.map { HomeMedia(url: host + $0, isVideo: !$0.hasSuffix("jpg")) }
  }

  /// A viewer whose video plays.
  struct Open {
    let viewer: MediaViewerPresenter
    let playback: VideoPlayback
    let player: AVPlayer

    @MainActor
    init(_ media: [HomeMedia], tapped: Int = 0, _ asked: Asked) async throws {
      viewer = MediaViewerPresenter(videos: asked.parts())
      viewer.open(try #require(MediaViewerItem(media: media, tapped: tapped)))
      let playback = try #require(viewer.playback)
      self.playback = playback
      await eventually { playback.player?.rate == 1 }
      player = try #require(playback.player)
    }
  }

  @Test func thePagesAreAllMediaInThePostsOrderAndOnlyTheTappedVideoPlays() async throws {
    let asked = Asked()
    let media = Self.media("a.jpg", "b.mp4", "c.jpg", "d.mp4")
    let open = try await Open(media, tapped: 1, asked)
    let (viewer, player) = (open.viewer, open.player)
    viewer.page(by: 1)
    #expect(viewer.item?.shown == media[2])
    #expect(viewer.playback == nil)
    #expect(player.rate == 0 && !open.playback.isPlaying)
    await eventually { player.currentItem == nil }
    viewer.page(by: 1)
    #expect(viewer.item?.shown == media[3])
    #expect(viewer.playback?.phase == .still)
    // Past the end nothing changes.
    viewer.page(by: 1)
    #expect(viewer.item?.shown == media[3])
    for _ in 0..<3 { viewer.page(by: -1) }
    #expect(viewer.item?.shown == media[0])
    #expect(viewer.item?.hasPrevious == false)
    #expect(asked.files.withLock { $0 } == ["b.mp4"])
  }

  /// The tile that counts the rest shows no play mark, so nobody asked for its sound.
  @Test func aVideoUnderTheCountOfTheRestWaitsForATapOfItsOwn() throws {
    let asked = Asked()
    let viewer = MediaViewerPresenter(videos: asked.parts())
    viewer.open(try #require(MediaViewerItem(media: Self.media("a.jpg", "b.mp4"), tapped: 1, plays: false)))
    #expect(viewer.playback?.phase == .still)
    #expect(asked.files.withLock { $0 }.isEmpty)
  }

  @Test func closingStopsTheVideoAndGivesTheSoundBack() async throws {
    let asked = Asked()
    let open = try await Open(Self.media("a.mp4"), asked)
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    #expect(asked.sound.withLock { $0 } == [.heard])
    // At once, not when its picture is back in its box.
    viewer.leave()
    #expect(player.rate == 0 && !playback.isPlaying)
    #expect(asked.sound.withLock { $0 } == [.heard, .over])
    viewer.close()
    #expect(viewer.item == nil)
    await eventually { player.currentItem == nil }
  }

  /// While the finger moves the frames are near its time, and the last one is at it.
  @Test func aVideoAFingerMovedStandsWhereTheFingerLeftIt() async throws {
    let open = try await Open(Self.media("a.mp4"), Asked())
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    await eventually { playback.length != nil }
    playback.pause()
    playback.beginMove()
    for step in 1...40 { playback.move(to: Double(step) * 0.31) }
    playback.endMove()
    await eventually { abs(player.currentTime().seconds - 12.4) < 0.01 }
    #expect(player.rate == 0)
    viewer.close()
  }

  /// The player is still on its way to where the first drag ended when the second one is over.
  @Test func aVideoMovedTwiceInARowStandsWhereTheSecondDragLeftIt() async throws {
    let open = try await Open(Self.media("a.mp4"), Asked())
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    await eventually { playback.length != nil }
    playback.pause()
    for steps in [[3], [8, 12.4]] {
      playback.beginMove()
      for step in steps { playback.move(to: step) }
      playback.endMove()
    }
    await eventually { abs(player.currentTime().seconds - 12.4) < 0.01 }
    #expect(player.rate == 0)
    viewer.close()
  }

  @Test func theVideoWaitsWhereItIsWhileTheAppIsInTheBackground() async throws {
    let asked = Asked()
    let open = try await Open(Self.media("a.mp4"), asked)
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    viewer.appLeftTheScreen()
    #expect(player.rate == 0 && player.currentItem != nil && !playback.isPlaying)
    #expect(asked.sound.withLock { $0 } == [.heard, .over])
    playback.play()
    await eventually { player.rate == 1 }
    viewer.close()
    #expect(asked.sound.withLock { $0 } == [.heard, .over, .heard, .over])
  }

  /// It names no tracks, as a stream does not, so nobody knows that no frame will come.
  final class SoundStream: AVURLAsset, @unchecked Sendable {
    override func loadTracks(
      withMediaType mediaType: AVMediaType,
      completionHandler: @escaping @Sendable ([AVAssetTrack]?, (any Error)?) -> Void
    ) {
      completionHandler([], nil)
    }

    /// Ten seconds of silence.
    static func file() throws -> URL {
      let url = URL.temporaryDirectory.appending(path: "sound-alone.wav")
      let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
      let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80_000))
      silence.frameLength = silence.frameCapacity
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: silence)
      return url
    }
  }

  /// Without a frame to wait for it must not stay on its way: only what is open can be played.
  @Test func aStreamOfSoundAloneThatWasStoppedAsItOpenedCanBePlayed() async throws {
    let file = try SoundStream.file()
    let viewer = MediaViewerPresenter(
      videos: VideoParts(asset: { _ in SoundStream(url: file) }, sound: { _, done in done() }))
    viewer.open(try #require(MediaViewerItem(media: Self.media("a.m3u8"), tapped: 0)))
    let playback = try #require(viewer.playback)
    viewer.appLeftTheScreen()
    await eventually { playback.phase == .open }
    #expect(!playback.isPlaying)
    playback.play()
    await eventually { playback.player?.rate == 1 }
    viewer.close()
  }

  /// The file comes after its page was left: it must not start behind the list.
  @Test func aVideoClosedWhileItLoadsNeverPlays() async throws {
    let asked = Asked()
    let (gate, arrive) = AsyncStream.makeStream(of: Void.self)
    let held = Task { for await _ in gate {} }
    let viewer = MediaViewerPresenter(videos: asked.parts(held: held))
    viewer.open(try #require(MediaViewerItem(media: Self.media("a.mp4"), tapped: 0)))
    let playback = try #require(viewer.playback)
    await eventually { asked.files.withLock { !$0.isEmpty } }
    viewer.close()
    arrive.finish()
    await playback.opened()
    #expect(playback.player == nil)
    #expect(asked.sound.withLock { $0 }.isEmpty)
  }

  @Test func anAddressThatIsNotPublicHTTPSIsNeverAskedFor() throws {
    let asked = Asked()
    for address in ["http://media.example.com/a.mp4", "https://192.168.1.4/a.mp4", "https://localhost/a.mp4"] {
      let viewer = MediaViewerPresenter(videos: asked.parts())
      viewer.open(try #require(MediaViewerItem(media: [HomeMedia(url: address, isVideo: true)], tapped: 0)))
      #expect(viewer.playback?.phase == .failed, "\(address)")
    }
    #expect(asked.files.withLock { $0 }.isEmpty)
  }

  @Test func aVideoTheSystemCannotPlayFailsAndTakesNoSound() async throws {
    let asked = Asked()
    let viewer = MediaViewerPresenter(videos: asked.parts())
    viewer.open(try #require(MediaViewerItem(media: Self.media("a.webm"), tapped: 0)))
    let playback = try #require(viewer.playback)
    await playback.opened()
    #expect(playback.phase == .failed)
    #expect(asked.sound.withLock { $0 }.isEmpty)
  }

  /// At the end the sound goes back at once, and the play button starts from the beginning.
  @Test func aVideoMovedToItsEndPlaysFromTheStartAgain() async throws {
    let asked = Asked()
    let open = try await Open(Self.media("a.mp4"), asked)
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    await eventually { playback.length != nil }
    playback.beginMove()
    playback.move(to: 60)
    playback.endMove()
    #expect(playback.time == playback.length && !playback.isPlaying)
    playback.play()
    #expect(playback.time == 0)
    await eventually { player.rate == 1 }
    viewer.close()
  }

  /// A stream's playlist can state more than it holds: the player stops for good before the stated length.
  @Test func aVideoThatEndsBeforeItsStatedLengthGivesTheSoundBackAndPlaysAgain() async throws {
    let asked = Asked()
    let open = try await Open(Self.media("a.mp4"), asked)
    let (viewer, playback, player) = (open.viewer, open.playback, open.player)
    await eventually { playback.length != nil }
    try #require(player.currentItem).forwardPlaybackEndTime = CMTime(seconds: 2, preferredTimescale: 600)
    await eventually { !playback.isPlaying }
    #expect(try playback.time < #require(playback.length) - 1)
    #expect(asked.sound.withLock { $0 } == [.heard, .over])
    playback.play()
    #expect(playback.time == 0)
    await eventually { player.rate == 1 }
    viewer.close()
  }
}
