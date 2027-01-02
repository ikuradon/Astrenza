import Dispatch
import Foundation
import Observation
import ResolverCore
import Resolvers
import SwiftUI

/// How much of each picture is there that is being downloaded, for the planets that stand for them (docs/spec.md,
/// "While something loads"). Each picture is observed on its own, so a step of one draws no other's planet again.
///
/// Whoever wants a picture downloads it, and nobody waits for the download of another: a picture is told of by its use,
/// as the box shows it, and the full screen has one of these for itself.
@MainActor @Observable
final class PictureArrivals {
  /// Of the lists.
  nonisolated static let shared = PictureArrivals()

  private struct Picture: Hashable {
    let url: String
    let use: ImageUse
  }

  @MainActor @Observable
  fileprivate final class Arrival {
    var part: Double
    /// Two lists may load it at the same time: what one of them gives up goes on for the other.
    @ObservationIgnored var loads: Set<UUID>

    init(_ part: Double, _ load: UUID) { (self.part, loads) = (part, [load]) }
  }

  private var arrivals: [Picture: Arrival] = [:]

  /// Empty, so from any thread, as the picture cache is made.
  nonisolated init() {}

  /// Nil: it is not being downloaded, or nobody said how large it is.
  func share(of url: String, _ use: ImageUse) -> LoadingShare? {
    arrivals[Picture(url: url, use: use)].map { .portion($0.part) }
  }

  /// What VoiceOver says of a picture that is on its way.
  static func spoken(_ share: LoadingShare?) -> String {
    guard let share else { return String(localized: "Loading") }
    return String(localized: "Loading, \(share.spoken)", comment: "VoiceOver, of a picture. How much is there, as 40%")
  }

  /// `part`: nil once the load ended.
  func tell(_ url: String, _ use: ImageUse, _ part: Double?, by load: UUID) {
    let picture = Picture(url: url, use: use)
    guard let arrival = arrivals[picture] else {
      if let part { arrivals[picture] = Arrival(part, load) }
      return
    }
    if let part {
      arrival.loads.insert(load)
      if part > arrival.part { arrival.part = part }
    } else if arrival.loads.remove(load) != nil, arrival.loads.isEmpty {
      arrivals[picture] = nil
    }
  }

  /// For one load of the picture cache, which tells from any thread. In the order it tells: a part that came after the
  /// end would stay for good.
  nonisolated func hears(of url: String, _ use: ImageUse) -> ImageCache.Arriving {
    let load = UUID()
    return { part in
      DispatchQueue.main.async { MainActor.assumeIsolated { self.tell(url, use, part, by: load) } }
    }
  }
}

/// The planet over the box of a picture.
struct PicturePlanet: View {
  let url: String
  let use: ImageUse
  let isOnPicture: Bool
  let wait: PictureWait

  var body: some View {
    LoadingPlanet(
      size: .picture, isOnPicture: isOnPicture, wait: wait, share: PictureArrivals.shared.share(of: url, use))
  }
}

extension View {
  /// VoiceOver says of the box of the picture at `url` that it is on its way, and how much of it is there; then, with
  /// `isPartly`, that the box cuts it.
  func saysPictureIsComing(_ isComing: Bool, _ url: String, _ use: ImageUse, isPartly: Bool = false) -> some View {
    modifier(PictureValue(url: url, use: use, isComing: isComing, isPartly: isPartly))
  }
}

private struct PictureValue: ViewModifier {
  let url: String
  let use: ImageUse
  let isComing: Bool
  let isPartly: Bool

  func body(content: Content) -> some View { content.accessibilityValue(value) }

  private var value: String {
    if isComing { return PictureArrivals.spoken(PictureArrivals.shared.share(of: url, use)) }
    return isPartly
      ? String(
        localized: "Partly shown", comment: "VoiceOver, of a picture in a list that is cut because it is very long")
      : ""
  }
}
