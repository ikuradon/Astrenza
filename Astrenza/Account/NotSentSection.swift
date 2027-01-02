import AstrenzaDesign
import NostrKit
import RelayCore
import SwiftUI
import Sync
import SyncCore

/// What the account wrote and no relay took (docs/spec.md, W6), in the settings: the only way to a reaction, a repost or
/// a deletion, which no list shows as a post. The page closes once nothing is left on it.
struct NotSentView: View {
  let writer: AccountWriter
  /// Whose it is, where there are several accounts.
  let owner: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form { NotSentSection(writer: writer, owner: owner) }
      .navigationTitle("Not sent")
      .navigationBarTitleDisplayMode(.inline)
      .onChange(of: writer.notSent.isEmpty) { _, isEmpty in if isEmpty { dismiss() } }
  }
}

struct NotSentSection: View {
  let writer: AccountWriter
  let owner: String?

  var body: some View {
    let items = writer.notSent
    if !items.isEmpty {
      Section {
        ForEach(items) { NotSentRow(notSent: $0, writer: writer) }
      } header: {
        if let owner { Text(verbatim: owner) }
      } note: {
        Text("No relay took these. Trying again goes on for up to three days.")
      }
    }
  }

  /// Text of somebody else's on one line, without the characters that would reorder what is around it.
  nonisolated static func line(_ text: String) -> String {
    RelayURL.displayForm(of: text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " "))
  }
}

private struct NotSentRow: View {
  let notSent: NotSent
  let writer: AccountWriter
  @State private var text: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline) {
        Text(title).font(.role(.noticeTitle))
        Spacer(minLength: 8)
        HomeRowTime(createdAt: notSent.item.createdAt)
      }
      if let text { Text(verbatim: text).font(.role(.noticeText)).foregroundStyle(.textSecondary).lineLimit(1) }
      Text(verbatim: reason).font(.role(.detail)).foregroundStyle(.textSecondary).lineLimit(4)
      HStack(spacing: Space.apart) {
        Button {
          Task { await writer.retry(notSent.id) }
        } label: {
          Text("Try again").takesTapsInLine(.usual)
        }
        Button(role: .destructive) {
          // A post has a text to lose, and what a deletion took away comes back.
          if [1, 5].contains(notSent.item.kind) { writer.discarding = notSent.id } else { discard() }
        } label: {
          Text("Discard").takesTapsInLine(.usual)
        }
      }
      .buttonStyle(.quiet(.inLine))
      .font(.role(.control))
      // The targets reach into the row's margin, which keeps the text as close as in the rows around it.
      .padding(.bottom, -8)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings.notSent")
    .task(id: notSent.id) { text = await writer.text(about: notSent.id).map(NotSentSection.line) }
  }

  private func discard() { Task { await writer.discard(notSent.id) } }

  private var title: LocalizedStringKey {
    switch notSent.item.kind {
    case 0: "Profile"
    case 1: "Post"
    case 3: "Follow list"
    case 5: "Deletion"
    case 6, 16: "Repost"
    case 7: "Reaction"
    case PinList.kind: "Pinned posts"
    case BookmarkList.kind: "Bookmarks"
    case EmojiList.kind: "Custom emoji"
    case 10_002: "Relay list"
    case PeopleList.followSetKind, PeopleList.starterPackKind: "List of people"
    case 10_050: "Message relays"
    default: "Event of kind \(String(notSent.item.kind))"
    }
  }

  private var reason: String {
    guard let relay = notSent.item.relay, let reason = notSent.item.reason else {
      return String(localized: "No relay answered.")
    }
    return NotSentSection.line("\(relay.string): \(UnsentReason(reason).text)")
  }
}
