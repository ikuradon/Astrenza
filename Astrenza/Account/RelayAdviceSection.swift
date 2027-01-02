import AstrenzaDesign
import Compose
import NostrKit
import RelayCore
import SwiftUI
import SyncCore

/// What "Your relays" suggests for the list as it is edited: each with its reason in numbers and a button that changes
/// the list above it, which only Save publishes.
struct RelayAdviceSection: View {
  let model: OwnRelaysModel

  var body: some View {
    let advice = model.advice
    if !advice.isEmpty {
      Section {
        ForEach(advice) { RelayAdviceRow(advice: $0, model: model) }
      } header: {
        Text("Suggestions")
      } note: {
        Text(
          """
          From what this iPhone noticed by itself: no relay was asked for it. Nothing changes before you save, and \
          “Not now” puts a suggestion away for 90 days.
          """)
      }
    }
  }
}

private struct RelayAdviceRow: View {
  let advice: RelayAdvice
  let model: OwnRelaysModel
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 24))
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: advice.reason.text).font(.role(.banner)).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("relays.advice")
      // Borderless buttons: in a form, plain ones make the whole row the tap target of them all.
      layout {
        Button(advice.reason.action) { model.take(advice) }
          .frame(minHeight: 44)
          .accessibilityIdentifier("relays.advice.take")
        Button("Not now") { model.suggestions?.putAway(advice) }
          .foregroundStyle(.textSecondary)
          .frame(minHeight: 44)
          .accessibilityIdentifier("relays.advice.putAway")
      }
      .buttonStyle(.borderless)
      .font(.role(.banner))
    }
    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
  }
}

extension RelayAdvice.Reason {
  @MainActor var text: String {
    switch self {
    case .silent(let relay, let days):
      String(
        localized: "\(relay.shownHost) did not answer on the last \(days) days it was tried, while other relays did.")
    case .refuses(let relay, let posts, let words):
      Sentences.joined(
        [String(localized: "\(relay.shownHost) refused your last \(posts) posts.")] + Self.sentence(words))
    case .alone(.writing, let relay, let people):
      String(
        localized: """
          Your posts go to one relay only. While it is down, nobody finds them. \(people) of the people you follow \
          write to \(relay.shownHost).
          """)
    case .alone(.reading, let relay, let people):
      String(
        localized: """
          Replies reach you on one relay only. While it is down, you miss them. \(people) of the people you follow \
          write to \(relay.shownHost).
          """)
    case .alone(.both, let relay, let people):
      String(
        localized: """
          You write to one relay only and read from one only. While it is down, nobody finds your posts and no reply \
          reaches you. \(people) of the people you follow write to \(relay.shownHost).
          """)
    case .unread(let relay, let people):
      String(
        localized: """
          \(people) of the people you follow write to \(relay.shownHost) and to none of the relays you read from. You \
          miss their posts.
          """)
    case .many(.reading, let count):
      String(
        localized: "You read from \(count) relays. Two to four are enough: many apps use only the first few of a list.")
    case .many(_, let count):
      String(
        localized: "You write to \(count) relays. Two to four are enough: many apps use only the first few of a list.")
    }
  }

  fileprivate var action: LocalizedStringKey {
    switch self {
    case .silent: "Remove"
    case .refuses: "Stop writing there"
    case .alone(.writing, _, _): "Add for writing"
    case .alone(.reading, _, _), .unread: "Add for reading"
    case .alone(.both, _, _): "Add for both"
    case .many(.reading, _): "Keep \(RelayAdvice.enough) for reading"
    case .many: "Keep \(RelayAdvice.enough) for writing"
    }
  }

  /// Why a relay refused: the app's own sentence, or the relay's words.
  @MainActor private static func sentence(_ words: String) -> [String] {
    let reason = UnsentReason(words)
    guard case .said = reason else { return [reason.text] }
    return reason.text.isEmpty ? [] : [String(localized: "It said: “\(reason.text)”")]
  }
}
