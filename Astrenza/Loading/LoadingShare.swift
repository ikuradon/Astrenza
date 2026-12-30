import Foundation
import SwiftUI
import SyncCore
import TimelineSources

/// How much of what somebody waits for is there already, where that is known (docs/spec.md, "While something loads"):
/// the planet's orbit shows it, and VoiceOver says it when it is asked.
enum LoadingShare: Hashable {
  case relays(answered: Int, of: Int)
  /// Of a picture's bytes, up to 1.
  case bytes(Double)

  /// Nil: no relay answered yet, or nobody knows.
  init?(_ answers: RelayAnswers?) {
    guard let answers, !answers.answered.isEmpty else { return nil }
    self = .relays(answered: answers.answered.count, of: answers.asked.count)
  }

  /// Up to 1.
  var part: Double {
    switch self {
    case .relays(let answered, let asked): Double(answered) / Double(max(asked, 1))
    case .bytes(let part): part
    }
  }

  var spoken: String {
    switch self {
    case .relays(let answered, let asked): String(localized: "\(answered) of \(asked) relays answered")
    case .bytes(let part): part.formatted(.percent.precision(.fractionLength(0)))
    }
  }
}

extension EnvironmentValues {
  /// Whom a list waits for that has no post yet (`ListPulls.first`): its rows are hosted by UIKit cells, so it is passed
  /// explicitly like the row activation.
  @Entry var firstPosts: RelayWait?
}

extension View {
  /// What VoiceOver says of a line or a box beside whose planet nothing is written.
  func accessibilityValue(_ share: LoadingShare?) -> some View { accessibilityValue(share?.spoken ?? "") }
}
