import Dispatch
import Observation
import SwiftUI

/// How much of each picture is there that is being downloaded, for the planets that stand for them (docs/spec.md,
/// "While something loads"). Each picture is observed on its own, so a step of one draws no other's planet again.
@MainActor @Observable
final class PictureArrivals {
  static let shared = PictureArrivals()

  @MainActor @Observable
  fileprivate final class Arrival {
    var part: Double

    init(_ part: Double) { self.part = part }
  }

  private var arrivals: [String: Arrival] = [:]

  /// Nil: it is not being downloaded, or nobody said how large it is.
  func share(of url: String) -> LoadingShare? { arrivals[url].map { .portion($0.part) } }

  /// What VoiceOver says of a picture that is on its way.
  static func spoken(_ share: LoadingShare?) -> String {
    guard let share else { return String(localized: "Loading") }
    return String(localized: "Loading, \(share.spoken)", comment: "VoiceOver, of a picture. How much is there, as 40%")
  }

  func came(_ url: String, _ part: Double) {
    guard let arrival = arrivals[url] else {
      arrivals[url] = Arrival(part)
      return
    }
    if part > arrival.part { arrival.part = part }
  }

  func ended(_ url: String) {
    if arrivals[url] != nil { arrivals[url] = nil }
  }

  /// For the picture cache, which tells from any thread. In the order it tells: a part that came after the end would
  /// stay for good.
  nonisolated static func tell(_ url: String, _ part: Double?) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        if let part { shared.came(url, part) } else { shared.ended(url) }
      }
    }
  }
}

/// The planet over the box of a picture.
struct PicturePlanet: View {
  let url: String
  let isOnPicture: Bool
  let wait: PictureWait

  var body: some View {
    LoadingPlanet(
      size: .picture, isOnPicture: isOnPicture, wait: wait, share: PictureArrivals.shared.share(of: url))
  }
}

extension View {
  /// VoiceOver says of the box of the picture at `url` that it is on its way, and how much of it is there.
  func saysPictureIsComing(_ isComing: Bool, _ url: String) -> some View {
    modifier(PictureValue(url: url, isComing: isComing))
  }
}

private struct PictureValue: ViewModifier {
  let url: String
  let isComing: Bool

  func body(content: Content) -> some View { content.accessibilityValue(value) }

  private var value: String {
    isComing ? PictureArrivals.spoken(PictureArrivals.shared.share(of: url)) : ""
  }
}
