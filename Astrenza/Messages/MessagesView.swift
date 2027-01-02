import Compose
import DirectMessages
import NostrKit
import SwiftUI
import TimelineSources

/// Opens a conversation on the stack of the tab it was tapped on.
struct OpenConversation {
  let handler: (Conversation) -> Void
}

extension EnvironmentValues {
  /// Nil in lists without an account.
  @Entry var openConversation: OpenConversation?
}

/// The Messages tab (docs/spec.md, "Direct messages"). Its model lives and runs with the session, not with the screen.
struct MessagesView: View {
  let model: MessagesModel
  let openRequests: () -> Void
  let chooseRelays: () -> Void
  var taps: TabTaps?
  @State private var isWritingNew = false
  @Environment(\.openConversation) private var open
  @Environment(\.showSettings) private var showSettings

  private var canWrite: Bool { model.session.writer.canWrite }
  private var isEmpty: Bool { model.conversations.isEmpty && model.requests.isEmpty }
  /// The signer does not want to be asked: older messages would stay closed too.
  private var isStopped: Bool {
    switch model.signerNotice {
    case .refused, .silent, .unreachable, .notRunning: true
    case .left, nil: false
    }
  }

  var body: some View {
    List {
      if canWrite, model.reach == .nowhere {
        MessageRelaysRow(choose: chooseRelays)
      }
      if let notice = model.signerNotice { SignerNoticeRow(notice: notice, model: model) }
      if !model.requests.isEmpty {
        Button(action: openRequests) {
          HStack {
            Label("Requests", systemImage: "tray")
            Spacer(minLength: 8)
            Text(model.requests.count, format: .number).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("messages.requests")
      }
      ForEach(model.conversations) { ConversationRow(summary: $0, model: model) }
      if model.signerReads, model.signerNotice == nil, !isEmpty { SignerAsksRow() }
      if model.isLoaded, canWrite, !isStopped { OlderMessagesRow(model: model) }
    }
    .listStyle(.plain)
    // Pulling goes on through it, but for the one with a button.
    .overlay { if isEmpty { nothing.allowsHitTesting(!canWrite) } }
    // The last conversation can be scrolled out from under the button.
    .contentMargins(.bottom, canWrite ? ComposeButton.size + 16 : 0, for: .scrollContent)
    .overlay(alignment: .bottom) {
      ListBottomBar(
        button: canWrite ? ComposeButton("New message", identifier: "messages.new") { isWritingNew = true } : nil,
        remote: model.session.writer.remote
      ) {
        if let problem = model.problem {
          BottomBanner(problem, systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("messages.problem")
        } else if model.session.writer.remote.relayWaits {
          SignerBanner(remote: model.session.writer.remote)
        }
      }
    }
    .refreshesOnPull(telling: model.pulls.relays, taps: taps) { await model.pull() }
    .saysWhatPullsBrought(model.pulls)
    .navigationTitle("Messages")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(isPresented: $isWritingNew) {
      NewMessageView(messages: model) { open?.handler($0) }
    }
    .makesWay { isWritingNew = false }
    .task { await model.watch(every: .seconds(60)) }
  }

  @ViewBuilder private var nothing: some View {
    if !canWrite {
      ContentUnavailableView {
        Label("Read-only account", systemImage: "lock")
      } description: {
        Text(
          """
          Messages are encrypted for your private key, and it is not on this device. Add it in Settings, under \
          Private key or signer, or connect a signer there, to read and write them.
          """)
      } actions: {
        if let showSettings {
          Button("Open Settings") { showSettings.handler(.signing) }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("messages.openSettings")
        }
      }
      // Or its button would be named so too.
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("messages.readOnly")
    } else if model.signerNotice != nil {
      // The row says why nothing is here.
      EmptyView()
    } else if model.signerReads {
      ContentUnavailableView {
        LoadingPlanet()
      } description: {
        Text("Your signer opens your messages, one after the other.")
      }
      .accessibilityIdentifier("messages.signerReads")
    } else if model.isLoaded, model.end != .loading {
      ContentUnavailableView {
        Label {
          Text("No messages yet")
        } icon: {
          NoMessagesSign()
        }
      }
      .accessibilityIdentifier("messages.empty")
    } else if model.problem == nil {
      LatePlanet(relays: model.pulls.first)
    }
  }
}

/// Conversations nobody the account follows wrote in, nor the account itself.
struct MessageRequestsView: View {
  let model: MessagesModel

  var body: some View {
    List {
      Section {
        ForEach(model.requests) { ConversationRow(summary: $0, model: model) }
      } header: {
        Text("From people you do not follow. Answering moves a conversation to the others.")
          .font(.footnote)
          .textCase(nil)
          .foregroundStyle(.secondary)
      }
    }
    .listStyle(.plain)
    .overlay { if model.requests.isEmpty { ContentUnavailableView("No requests", systemImage: "tray") } }
    .navigationTitle("Requests")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// One conversation: who it is with, its last message and when that was, and a dot when something is new.
private struct ConversationRow: View {
  let summary: ConversationSummary
  let model: MessagesModel
  @ScaledMetric(relativeTo: .body) private var avatar = 48.0
  @Environment(\.openConversation) private var open
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let last = summary.last
    Button {
      open?.handler(summary.conversation)
    } label: {
      HStack(alignment: .top, spacing: 12) {
        MessageAvatar(
          conversation: summary.conversation, account: model.session.account, people: model.people,
          size: min(avatar, 72))
        VStack(alignment: .leading, spacing: 2) {
          header(last)
          HStack(alignment: .top, spacing: 8) {
            Text(verbatim: words(of: last))
              .font(.subheadline)
              .foregroundStyle(summary.isUnread ? .primary : .secondary)
              .lineLimit(2)
              .frame(maxWidth: .infinity, alignment: .leading)
            if summary.isUnread {
              Circle().fill(.tint).frame(width: 10, height: 10).padding(.top, 5)
                .accessibilityLabel("Unread")
            }
          }
          if summary.hasFailed {
            Label("Not sent", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
          } else if last.delivery == .waiting {
            Text("Sending…").font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("messages.conversation")
    .task(id: last.author) { if summary.conversation.isGroup { model.people.show([last.author]) } }
  }

  /// The last text, with its writer's name where the row does not say it anyway.
  private func words(of last: ShownMessage) -> String {
    if last.author == model.session.account { return String(localized: "You: \(last.text)") }
    guard summary.conversation.isGroup else { return last.text }
    return String(localized: "\(model.people.name(of: last.author)): \(last.text)")
  }

  /// The time under the name at the largest sizes, where the name would have no room beside it.
  private func header(_ last: ShownMessage) -> some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    return layout {
      Text(verbatim: model.people.title(of: summary.conversation, named: summary.subject))
        .font(.headline)
        .fontWeight(summary.isUnread ? .bold : .semibold)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      HomeRowTime(
        createdAt: last.time, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
    }
  }
}

/// The account named no relay for messages, so nobody can write to it.
private struct MessageRelaysRow: View {
  let choose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Nobody can write to you yet", systemImage: "envelope.badge.shield.half.filled").font(.headline)
      Text("Messages reach you on relays you choose for them. You have not chosen any.")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Button("Choose relays", action: choose)
        .buttonStyle(.borderedProminent)
        .tint(.accentFill)
        .accessibilityIdentifier("messages.chooseRelays")
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("messages.unreachable")
  }
}

/// The last row: older messages load by themselves when it comes on screen, or on a tap (`MessagesModel.loadsAlone`).
struct OlderMessagesRow: View {
  let model: MessagesModel
  /// Whether it is, for a list that makes all its rows at once.
  var isInSight = true

  private struct Look: Equatable {
    let end: TimelineEnd
    let isInSight: Bool
  }

  var body: some View {
    let share = model.end.isLoading ? LoadingShare(model.pulls.first.answers) : nil
    Button {
      Task { await model.loadOlder() }
    } label: {
      VStack(spacing: 2) {
        HStack(spacing: 6) {
          if model.end == .loading { LoadingPlanet(size: .small, share: share).accessibilityHidden(true) }
          Text(label)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(model.end.isTappable ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        // A blank line keeps the reason's place.
        Text(verbatim: model.end.reason ?? " ").font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(!model.end.isTappable)
    .accessibilityValue(share)
    .listRowSeparator(.hidden, edges: .bottom)
    .accessibilityIdentifier("messages.older")
    .task(id: Look(end: model.end, isInSight: isInSight)) {
      if isInSight, model.end == .more, model.loadsAlone { await model.loadOlder() }
    }
  }

  private var label: LocalizedStringKey {
    switch model.end {
    case .loading, .loadingPartly: "Loading messages…"
    // Messages have no people to wait for.
    case .more, .failed, .quiet, .people: "Load older messages"
    case .exhausted: "No older messages found"
    }
  }
}
