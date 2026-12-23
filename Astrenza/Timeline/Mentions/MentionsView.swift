import SwiftUI
import TimelineSources

/// The Mentions tab (docs/spec.md). The model lives and runs with the session, not with the screen, as the Profile
/// tab's does (`ProfileView`).
struct MentionsView: View {
  let model: MentionsTimelineModel

  var body: some View {
    Group {
      if let source = model.source {
        CollectionTimelineList(source: source)
          .id(ObjectIdentifier(source))
          .overlay {
            if isEmpty(source) {
              ContentUnavailableView("Nobody has mentioned you yet", systemImage: "at")
                // A pull and the end row work through it.
                .allowsHitTesting(false)
                .accessibilityIdentifier("mentions.empty")
            }
          }
      } else {
        ProgressView()
      }
    }
    .overlay(alignment: .bottom) {
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.callout)
          .lineLimit(2)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.thickMaterial, in: .rect(cornerRadius: 12))
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
          .accessibilityIdentifier("mentions.problem")
      }
    }
    .navigationTitle("Mentions")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
  }

  /// No entry, and nothing that may bring one is loading: the end row says so.
  private func isEmpty(_ source: HomeTimelineSource) -> Bool {
    guard source.rows.count == 1, case .end(let end) = source.rows.first?.content else { return false }
    return end != .loading
  }
}
