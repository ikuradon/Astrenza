import RelayCore
import RelayPool
import SwiftUI

/// The bottom of Home, over the list: the button that opens the composer, and beside it one banner at a time: the remote
/// signer's, a problem, a relay's question, a relay that waits for the signer, the preview server's, what the relays of a
/// search do otherwise.
struct HomeBottomBar: View {
  let session: AccountSession
  let problem: String?
  let notice: SearchTimelineNotice?
  let openDiagnostics: () -> Void
  let putAway: (SearchTimelineNotice) -> Void

  var body: some View {
    ListBottomBar(
      // On a read-only account too, where the writer says what is missing.
      button: ComposeButton(identifier: "home.compose") { session.writer.compose(at: .newPost) },
      remote: session.writer.remote
    ) {
      if let problem {
        Button(action: openDiagnostics) {
          Label(problem, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .lineLimit(2)
            .bottomBannerStyle()
        }
        .tint(.primary)
        .accessibilityIdentifier("home.problem")
      } else if let question = session.relayQuestion {
        RelayQuestionBanner(question: question).id(question.id)
      } else if session.writer.remote.relayWaits {
        SignerBanner(remote: session.writer.remote)
      } else if let trouble = session.mediaServer.trouble, !session.mediaServer.isLineRead {
        MediaServerBanner(model: session.mediaServer, trouble: trouble)
      } else if let notice {
        SearchTimelineBanner(notice: notice) { putAway(notice) }
      }
    }
  }
}

/// A relay Home reads from asks who is reading (docs/spec.md, "Posting", AUTH). It waits as long as the person likes.
private struct RelayQuestionBanner: View {
  let question: RelayQuestion
  /// The next relay's question takes the place of an answered one: a second tap meant for the first must not answer it,
  /// nor reach the post behind the banner.
  @State private var takesTaps = false
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("\(question.relayName) wants to know who is reading", systemImage: "person.badge.key")
        .font(.callout)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.relayQuestion")
      // Not `ViewThatFits`: two buttons of one width cut the longer title off where both would just fit.
      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: 10) { answers }
      } else {
        HStack(spacing: 10) { answers }
      }
    }
    .bottomBannerStyle()
    .task {
      try? await Task.sleep(for: .milliseconds(500))
      takesTaps = true
    }
  }

  private var answers: some View {
    ForEach(question.choices) { choice in
      Button {
        guard takesTaps else { return }
        Task { await choice.take() }
      } label: {
        Text(choice.title).lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.capsule)
      .accessibilityHint(Text(choice.hint))
      .accessibilityIdentifier("home.relayQuestion.\(choice.id)")
    }
  }
}
