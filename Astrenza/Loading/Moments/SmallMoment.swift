import Foundation
import NostrKit
import SwiftUI
import TimelineSources
import UIKit

/// A small surprise that is over in a moment (docs/spec.md, "Small surprises"; decision 0011): it plays once over what
/// stands in its place anyway.
enum SmallMoment: String, CaseIterable {
  /// The heart is the planet for a moment.
  case heartPlanet = "heart-planet"
  /// The moon goes once round the heart.
  case heartMoon = "heart-moon"
  /// The moon goes half round the arrows and leaves.
  case repostMoon = "repost-moon"
  /// The planet rises beside "Nothing new" and sets.
  case linePlanet = "line-planet"

  /// How often it comes in its place, 1 being always.
  var share: Double {
    switch self {
    case .heartPlanet, .heartMoon: 1.0 / 4
    case .repostMoon, .linePlanet: 1.0 / 2
    }
  }

  /// Where one is chosen for all (docs/spec.md, "The far side of the moon").
  var place: SurprisePlace? {
    switch self {
    case .heartPlanet, .heartMoon: .heart
    case .repostMoon: .repost
    case .linePlanet: nil
    }
  }

  /// How long it takes, in seconds.
  var length: Double {
    switch self {
    case .heartPlanet: 0.38
    case .heartMoon: 0.5
    case .repostMoon: 0.56
    case .linePlanet: PullRule.Times.nothingNew / .seconds(1)
    }
  }

  /// The one of `moments` that a throw between 0 and 1 picks. Nil is what their shares leave: today's look.
  static func picked(
    from moments: [SmallMoment], by chance: Double, _ often: HowOften = .asMeant
  ) -> SmallMoment? {
    often.pick(from: moments, by: chance) { $0.share }
  }

  /// The one that plays now, if any.
  @MainActor static func next(of moments: [SmallMoment], farSide: FarSide = .shared) -> SmallMoment? {
    if Stillness.isOn { return nil }
    #if DEBUG
      let named = UserDefaults.standard.string(forKey: "AstrenzaMoments") ?? ""
      if let moment = moments.first(where: { named.split(separator: ",").contains(Substring($0.rawValue)) }) {
        return moment
      }
    #endif
    if let place = moments.first?.place,
      case .only(let moment) = farSide.choice(at: place, among: moments, name: \.rawValue)
    {
      return moment
    }
    return Chance.isOn ? picked(from: moments, by: .random(in: 0..<1), farSide.often) : nil
  }
}

/// Whether chance picks the small surprises. Nothing in a test hangs on it: with the fixture account and in the unit
/// tests only those come that an argument or the test names.
enum Chance {
  static let isOn: Bool = {
    #if DEBUG
      if UserDefaults.standard.string(forKey: "AstrenzaAccountFixture") != nil { return false }
      return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    #else
      return true
    #endif
  }()
}

/// A moment at a button of a post, for the post that was tapped: its cell may draw another one before it is over.
struct PostMoment: Equatable {
  let post: EventID
  let kind: SmallMoment
  /// Two in a row on one post are two.
  private let id = UUID()

  init(_ kind: SmallMoment, on post: EventID) { (self.post, self.kind) = (post, kind) }

  /// What plays on `post`; `isDone`: the button shows what the tap did. Taken back or failed, nothing does.
  func shown(on post: EventID, isDone: Bool) -> SmallMoment? { isDone && post == self.post ? kind : nil }
}

extension Binding<PostMoment?> {
  /// A tap on a button of `post`: one of `moments` plays now and then, and what played before is over.
  @MainActor func play(_ moments: [SmallMoment], on post: EventID) {
    let moment = SmallMoment.next(of: moments).map { PostMoment($0, on: post) }
    wrappedValue = moment
    guard let moment else { return }
    Task {
      try? await Task.sleep(for: .seconds(moment.kind.length))
      if wrappedValue == moment { withAnimation(.linear(duration: 0.1)) { wrappedValue = nil } }
    }
  }
}

extension View {
  /// Plays `moment` over this symbol, whose room stays as it is. `counts`: it is found when it is seen here.
  func plays(_ moment: SmallMoment?, counts: Bool = true) -> some View {
    let surprise = counts ? moment.flatMap(AppSurprise.init) : nil
    // The planet has the heart's shape, but not its smooth edge. The heart is there again at once when the planet goes.
    return opacity(moment == .heartPlanet ? 0 : 1)
      .animation(nil, value: moment)
      .background { if moment == .heartMoon { Surprise(.heartMoon(isBehind: true)) } }
      .overlay {
        switch moment {
        case .heartPlanet: Surprise(.heartPlanet, counts: surprise)
        case .heartMoon: Surprise(.heartMoon(isBehind: false), counts: surprise)
        case .repostMoon: Surprise(.repostMoon, counts: surprise)
        case .linePlanet, nil: EmptyView()
        }
      }
  }
}
