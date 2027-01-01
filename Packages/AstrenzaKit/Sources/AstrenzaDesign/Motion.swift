import SwiftUI

#if canImport(UIKit)
  import UIKit
#endif

/// How long things take. What moves only to please is not among them: it asks whether the phone is to be still.
public enum Motion: CaseIterable, Sendable {
  /// Something answers a tap: buttons come and go.
  case answer
  /// Something comes or goes where nothing else moves.
  case fade
  /// Something goes from one place to another.
  case move

  public var seconds: Double {
    switch self {
    case .answer: 0.15
    case .fade: 0.2
    case .move: 0.35
    }
  }

  /// With Reduce Motion nothing travels: what would move is there at once.
  public func animation(reducesMotion: Bool) -> Animation? {
    switch self {
    case .answer, .fade: .easeInOut(duration: seconds)
    case .move: reducesMotion ? nil : .spring(duration: seconds, bounce: 0)
    }
  }

  /// The same, as the phone is set now.
  @MainActor public var animation: Animation? { animation(reducesMotion: Self.isReduced) }

  @MainActor private static var isReduced: Bool {
    #if canImport(UIKit)
      UIAccessibility.isReduceMotionEnabled
    #else
      false
    #endif
  }
}
