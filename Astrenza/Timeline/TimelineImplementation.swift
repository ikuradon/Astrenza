/// The timeline list implementations compared by the row-stability spike (plan 4.3, 4.5 d).
/// `TimelineListView` switches over every case; implementations live in their own directory.
enum TimelineImplementation: String, CaseIterable, Identifiable, Sendable {
  /// Plain `ScrollView` + `LazyVStack` without anchoring. Baseline for the probe's sensitivity checks.
  case naive
  /// `UICollectionView` with `contentOffset` compensation and SwiftUI cells (`Timeline/Collection/`).
  case collection
  /// SwiftUI `ScrollView` + `LazyVStack` with `ScrollPosition` compensation (`Timeline/SwiftUI/`).
  case swiftUI
  /// SwiftUI `List` with `ScrollPosition` compensation (`Timeline/SwiftUI/`).
  case swiftUIList

  var id: String { rawValue }
}
