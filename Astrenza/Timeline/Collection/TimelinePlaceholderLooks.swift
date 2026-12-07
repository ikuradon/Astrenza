import SwiftUI
import UIKit

// Placeholder looks for pull-to-refresh and the "N new"/"N more" indicator (decision 0002: they wait for the
// owner's look decision, M2b-0u). Only the looks live here; the behaviour is in the container and the source, so
// the owner's design replaces this file alone.

/// Shown in the area a pull reveals above the first row. Changes only its text, never its frame or the list's insets.
final class TimelineRefreshPlaceholder: UIView {
  static let height: CGFloat = 44
  private let label = UILabel()
  private var armed = true

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .preferredFont(forTextStyle: .footnote)
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    label.frame = bounds
    addSubview(label)
    accessibilityIdentifier = "timeline.refreshPlaceholder"
    update(armed: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// `armed`: lifting the finger now refreshes.
  func update(armed: Bool) {
    guard armed != self.armed else { return }
    self.armed = armed
    label.text = armed ? "Release to refresh" : "Pull to refresh"
  }
}

/// The "N new" / "N more" indicator: posts inserted above the reading position, and late inserts and removals
/// waiting under rule R11. An overlay: it changes no layout. Tapping it calls `action`.
struct TimelinePendingIndicator: View {
  let newCount: Int
  let waitingCount: Int
  let action: () -> Void

  var body: some View {
    if newCount > 0 || waitingCount > 0 {
      Button(action: action) {
        Label(title, systemImage: "arrow.up")
          .font(.footnote.weight(.semibold))
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
      }
      .buttonStyle(.borderedProminent)
      .padding(.top, 8)
      .accessibilityIdentifier("timeline.pendingIndicator")
    }
  }

  private var title: String {
    [newCount > 0 ? "\(newCount) new" : nil, waitingCount > 0 ? "\(waitingCount) more" : nil]
      .compactMap { $0 }.joined(separator: " · ")
  }
}
