import AVFoundation
import Observation
import TimelineSources

/// One video of the viewer, from the tap that plays it until its page is left (decision 0009). Before the tap nothing
/// of it is asked for, and after `stop()` nothing of it goes on: its load, its player and its sound end. Only the frame
/// it stopped at stays a moment longer, for the viewer's way out.
@MainActor @Observable
final class VideoPlayback {
  enum Phase: Equatable {
    /// Waits for the tap.
    case still
    /// Asked for; its first frame is not there yet.
    case opening
    case open
    /// The system cannot play it, or it did not come.
    case failed
  }

  private(set) var phase = Phase.still
  /// It plays, or goes on by itself once more of it has arrived.
  private(set) var isPlaying = false
  /// It stands still until more of it arrives.
  private(set) var isWaiting = false
  /// Where it is, in seconds.
  private(set) var time = 0.0
  /// In seconds; nil: not known, or a live stream, which has none.
  private(set) var length: Double?
  private(set) var hasSound = false
  private(set) var isMuted = false
  private(set) var player: AVPlayer?
  /// The finger moves its time.
  private(set) var isMoving = false

  @ObservationIgnored private let address: String
  @ObservationIgnored private let parts: VideoParts
  @ObservationIgnored private var opening: Task<Void, Never>?
  @ObservationIgnored private var asset: AVURLAsset?
  @ObservationIgnored private var watches: [NSKeyValueObservation] = []
  @ObservationIgnored private var clock: Any?
  @ObservationIgnored private var ends: [any NSObjectProtocol] = []
  /// The user wants it to play: what still has to happen for it stops when they do not any more.
  @ObservationIgnored private var isWanted = false
  /// The phone's sound is being changed for it, and it plays right after.
  @ObservationIgnored private var isStarting = false
  @ObservationIgnored private var holdsSound = false
  /// False for a file with sound alone: there is no frame to wait for.
  @ObservationIgnored private var hasFrames = true
  @ObservationIgnored private var playsAfterMove = false
  /// The player was not told to go exactly to the finger's time: only near it, or not yet.
  @ObservationIgnored private var isAstray = false
  /// Moves the player has not made yet: until then it still says the time before.
  @ObservationIgnored private var seeks = 0
  /// The player came to the end, and was not moved since.
  @ObservationIgnored private var hasEnded = false
  @ObservationIgnored private var isOver = false
  /// How many of its bytes `parts` was told of.
  @ObservationIgnored private var told: Int64 = 0

  init(_ address: String, parts: VideoParts) {
    self.address = address
    self.parts = parts
  }

  /// The tap: loads the video and plays it.
  func start() {
    guard phase == .still, !isOver else { return }
    guard HomeTimelineSource.isLoadable(address), let url = URL(string: address) else { return fail() }
    phase = .opening
    isWanted = true
    opening = Task { [weak self, parts] in
      let asset = await parts.asset(url)
      await self?.open(asset)
    }
  }

  /// Its width by its height, once the file said so.
  var shape: CGFloat? {
    guard let size = player?.currentItem?.presentationSize, size.width > 0, size.height > 0 else { return nil }
    return size.width / size.height
  }

  func toggle() {
    if isPlaying { pause() } else { play() }
  }

  func play() {
    guard let player, phase != .failed, !isOver else { return }
    if isAtEnd { move(to: 0) }
    (isWanted, isStarting, isPlaying) = (true, true, true)
    holdsSound = hasSound
    parts.sound(hasSound ? .heard : .none) { [weak self] in
      Task { @MainActor in
        guard let self, self.isStarting else { return }
        self.isStarting = false
        player.play()
      }
    }
  }

  func pause() {
    (isWanted, isStarting, isPlaying, playsAfterMove) = (false, false, false, false)
    player?.pause()
  }

  func toggleMute() {
    isMuted.toggle()
    player?.isMuted = isMuted
  }

  /// The finger takes the slider, or the video itself.
  func beginMove() {
    guard !isMoving else { return }
    let plays = isPlaying
    pause()
    (isMoving, playsAfterMove) = (true, plays)
  }

  func move(to seconds: Double) {
    time = min(max(seconds, 0), length ?? 0)
    hasEnded = false
    isAstray = true
    if !isMoving || seeks == 0 { seek() }
  }

  /// To the time. While the finger moves only near it, and one step after the other: each new one would end the one
  /// before it, and no frame would show until the finger rests.
  private func seek() {
    guard let player else { return }
    let goal = time
    isAstray = isMoving
    let tolerance = isMoving ? CMTime(value: 1, timescale: 4) : .zero
    seeks += 1
    player.seek(
      to: CMTime(seconds: goal, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.seeks -= 1
        if self.isMoving, self.seeks == 0, self.time != goal { self.seek() }
      }
    }
  }

  /// The finger lets go. At the end there is nothing to go on with.
  func endMove() {
    guard isMoving else { return }
    isMoving = false
    if isAstray { seek() }
    if playsAfterMove, !isAtEnd { play() }
  }

  /// The app left the screen: the video waits where it is.
  func interrupt() {
    pause()
    tellLoad(of: player?.currentItem)
    giveSoundBack()
  }

  /// Its first frame is on the screen.
  func showsFrame() {
    if phase == .opening { phase = .open }
  }

  /// Its page is left. It plays no more.
  func stop() {
    guard !isOver else { return }
    isOver = true
    end()
  }

  /// The file was looked at, or its page was left before (tests).
  func opened() async { await opening?.value }

  /// Not by the time alone: a stream can end well before the length its playlist states, and a player told to go on
  /// from there waits for ever.
  private var isAtEnd: Bool { hasEnded || length.map { time >= $0 - 0.1 } ?? false }

  private func fail() {
    phase = .failed
    end()
  }

  private func end() {
    opening?.cancel()
    asset?.cancelLoading()
    pause()
    watches = []
    if let clock { player?.removeTimeObserver(clock) }
    ends.forEach(NotificationCenter.default.removeObserver)
    (clock, ends) = (nil, [])
    let item = player?.currentItem
    tellLoad(of: item)
    isWaiting = false
    giveSoundBack()
    Task {
      try? await Task.sleep(for: .seconds(0.5))
      player?.replaceCurrentItem(with: nil)
      // Its load went on while the last frame stayed, and the log says how much that was a moment after the end.
      try? await Task.sleep(for: .seconds(0.5))
      tellLoad(of: item)
    }
  }

  /// The player's own log says what came over the network, of a file as of a stream.
  private func tellLoad(of item: AVPlayerItem?) {
    guard let item else { return }
    Task {
      let events = await item.accessLog?.events ?? []
      let all = events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) }
      guard all > told else { return }
      parts.loaded(all - told)
      told = all
    }
  }

  private func giveSoundBack() {
    guard holdsSound else { return }
    holdsSound = false
    parts.sound(.over) {}
  }

  private func open(_ asset: AVURLAsset) async {
    guard !isOver else { return }
    self.asset = asset
    let tracks = await Self.tracks(of: asset)
    guard !isOver else { return }
    guard let tracks else { return fail() }
    (hasFrames, hasSound) = (tracks.frames, tracks.sound)
    let item = AVPlayerItem(asset: asset)
    let player = AVPlayer(playerItem: item)
    player.isMuted = isMuted
    self.player = player
    watch(player, item)
    if isWanted { play() }
  }

  /// What the file holds; nil when the system cannot play it. That includes one whose frames it cannot decode: it would
  /// play the sound over black. A stream (HLS) names no tracks before it plays and counts as one with both.
  private nonisolated static func tracks(of asset: AVURLAsset) async -> (frames: Bool, sound: Bool)? {
    do {
      guard try await asset.load(.isPlayable) else { return nil }
      let frames = try await asset.loadTracks(withMediaType: .video)
      let sound = try await asset.loadTracks(withMediaType: .audio)
      if frames.isEmpty, sound.isEmpty { return (true, true) }
      var decodes = frames.isEmpty
      for track in frames where !decodes { decodes = try await track.load(.isDecodable) }
      return decodes ? (!frames.isEmpty, !sound.isEmpty) : nil
    } catch {
      return nil
    }
  }

  private func watch(_ player: AVPlayer, _ item: AVPlayerItem) {
    let changed: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.update() } }
    watches = [
      player.observe(\.timeControlStatus) { _, _ in changed() }, item.observe(\.status) { _, _ in changed() },
      item.observe(\.duration) { _, _ in changed() },
    ]
    clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.update() }
    }
    ends = [
      NotificationCenter.default.addObserver(
        forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.fail() }
      },
      NotificationCenter.default.addObserver(
        forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.hasEnded = true
          self?.update()
        }
      },
    ]
  }

  private func update() {
    guard !isOver, phase != .failed, let player, let item = player.currentItem else { return }
    guard item.status != .failed else { return fail() }
    isPlaying = isStarting || player.timeControlStatus != .paused
    isWaiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    length = item.duration.isNumeric && item.duration.seconds > 0 ? item.duration.seconds : nil
    if !isMoving, seeks == 0, player.currentTime().isNumeric { time = player.currentTime().seconds }
    // A stream does not say that it holds sound alone: no frame comes, but it plays on. One that was stopped before
    // does not, and is known by its size: a video has one as soon as it is ready.
    let playsOn = player.timeControlStatus == .playing && time >= 0.5
    let hasNoFrame = !hasFrames || !isPlaying && item.presentationSize == .zero
    if playsOn || hasNoFrame && item.status == .readyToPlay { showsFrame() }
    // Played to its end.
    if !isPlaying, isAtEnd { giveSoundBack() }
  }
}
