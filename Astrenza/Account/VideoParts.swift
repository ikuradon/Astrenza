import AVFoundation
import RelayCore
import RelayPool

/// What a video makes of the phone's sound.
enum VideoSound: Sendable {
  /// It is heard, with the silent switch on too, and another app's sound stops.
  case heard
  /// It has none: another app's goes on.
  case none
  /// It stopped: another app's comes back.
  case over
}

/// What a video is played with (decision 0009): its file and the phone's sound. The fixture account and the tests bring
/// their own.
struct VideoParts: Sendable {
  let asset: @Sendable (URL) async -> AVURLAsset
  /// Changes the sound, one change after the other, and says when it is done.
  let sound: @Sendable (VideoSound, _ done: @escaping @Sendable () -> Void) -> Void
  /// Told how many bytes more came of a video (docs/spec.md, "Data use").
  var loaded: @Sendable (Int64) -> Void = { _ in }

  /// The file from its address, which the system's player loads itself: `VideoPlayback` checks it first.
  static let app = VideoParts(
    asset: { url in
      // The player would send and keep the cookies of the app's shared storage, which nothing else in the app uses.
      HTTPCookieStorage.shared.cookieAcceptPolicy = .never
      return AVURLAsset(
        url: url,
        options: [
          AVURLAssetHTTPUserAgentKey: RelayPoolConfiguration(seed: 0).userAgent,
          AVURLAssetReferenceRestrictionsKey: references.rawValue,
        ])
    },
    sound: { use, done in
      // The system takes its time for these, so not on the main thread.
      soundQueue.async {
        let session = AVAudioSession.sharedInstance()
        switch use {
        case .heard:
          try? session.setCategory(.playback, mode: .moviePlayback)
          try? session.setActive(true)
        case .none: try? session.setCategory(.ambient)
        case .over: try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        done()
      }
    },
    loaded: { DataUseMeter.app.of(.videos).count(down: $0) })

  /// A QuickTime file may name others to play instead of itself: none on the device. Not `forbidAll`: its
  /// `forbidCrossSiteReference` also refuses a server that redirects to another host, as most media servers do.
  private static let references: AVAssetReferenceRestrictions = [
    .forbidRemoteReferenceToLocal, .forbidLocalReferenceToRemote, .forbidLocalReferenceToLocal,
  ]

  private static let soundQueue = DispatchQueue(label: "video.sound")
}
