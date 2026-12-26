import RelayCore
import SwiftUI
import Sync
import SyncCore

/// What the relays of a timeline that searches do otherwise than it needs (docs/spec.md, "Timelines"), a line for each.
struct SearchTimelineNotice: Hashable {
  let lines: [String]

  /// `nil`: nothing, or the timeline does not search.
  init?(_ state: SyncState, of subject: TimelineSubject?) {
    guard subject?.asked?.search != nil else { return nil }
    let leftOut = state.leftOut.sorted { $0.key < $1.key }.compactMap { Self.line($0.key.shownHost, $0.value) }
    let lines = leftOut + state.sendsNoNews.sorted().map { Self.sendsNoNews($0.shownHost) }
    guard !lines.isEmpty else { return nil }
    self.lines = lines
  }

  /// Why no relay is left to ask for older posts.
  static func whyNoRelay(_ state: SyncState) -> String? {
    guard !state.leftOut.isEmpty else { return nil }
    return state.leftOut.sorted { $0.key < $1.key }.map { relay, reason in
      line(relay.shownHost, reason) ?? "\(relay.shownHost): \(DiagnosticsSummary.describe(reason))"
    }
    .joined(separator: "\n")
  }

  private static func line(_ host: String, _ reason: LeftOutReason) -> String? {
    switch reason {
    case .doesNotSearch: String(localized: "\(host) does not say that it can search, so it is not asked.")
    case .sortsByFit:
      String(localized: "\(host) lists what fits best, not what is newest. It cannot be asked for older posts.")
    case .searchRefused(let words) where words.isEmpty: String(localized: "\(host) refused the search.")
    case .searchRefused(let words):
      String(localized: "\(host) refused the search: “\(NotSentSection.line(words))”")
    default: nil
    }
  }

  private static func sendsNoNews(_ host: String) -> String {
    String(localized: "\(host) sends no new posts by itself. Pull down to ask for them.")
  }
}

/// The notice over the bottom of the timeline, until it is put away.
struct SearchTimelineBanner: View {
  let notice: SearchTimelineNotice
  let putAway: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Label {
        // Of many relays the rest is in the diagnostics: the posts stay in sight.
        Text(verbatim: notice.lines.joined(separator: "\n")).lineLimit(12).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "magnifyingglass")
      }
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("home.searchNotice")
      Button(action: putAway) {
        Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(minWidth: 32, minHeight: 32)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .accessibilityLabel("Put away")
      .accessibilityIdentifier("home.searchNotice.close")
    }
    // At the largest sizes it would cover what is being read.
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .bottomBannerStyle()
  }
}
