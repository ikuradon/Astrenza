import AstrenzaDesign
import Compose
import DirectMessages
import NostrKit
import SwiftUI
import TimelineSources

/// One conversation (docs/spec.md, "Direct messages"): its messages as bubbles, the newest at the bottom, and the field
/// to write in under them.
///
/// A SwiftUI scroll view, not the timeline's container: this list grows at the bottom only while the reader is there, and
/// at the top only while it rests (`ConversationModel`), by a height that is then added to how far it is scrolled. Its
/// rows are not lazy: heights that are guessed until a row shows would move what is read.
struct ConversationView: View {
  @Bindable var model: ConversationModel
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var scrolled = Scrolled()
  /// The oldest message shown is less than two screens away.
  @State private var isNearTop = false
  @State private var isResting = true
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.timelineOpenAuthor) private var openAuthor

  /// How far the list is scrolled, and the height of its content and the oldest message that is for. Not observed:
  /// nothing draws them.
  @MainActor private final class Scrolled {
    var top: CGFloat = 0
    var height: CGFloat = 0
    var first: EventID?
  }

  private struct Place: Equatable {
    let isAtEnd: Bool
    let isNearTop: Bool
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        top
        ForEach(Array(model.shown.enumerated()), id: \.element.id) { index, message in
          MessageRow(message: message, before: index > 0 ? model.shown[index - 1] : nil, model: model)
        }
      }
      .padding(.horizontal, 12)
      .padding(.bottom, 8)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: { height in
        // A default scroll anchor does not do this: it lets go once the list was scrolled. Never under a finger: it
        // would end the drag, and leave a keyboard that follows it half open.
        let first = model.shown.first?.id
        if isResting, model.isAtEnd {
          position.scrollTo(edge: .bottom)
        } else if isResting, first != scrolled.first {
          position.scrollTo(y: scrolled.top + height - scrolled.height)
        }
        (scrolled.first, scrolled.height) = (first, height)
      }
    }
    .defaultScrollAnchor(.bottom)
    .defaultScrollAnchor(.top, for: .alignment)
    .scrollPosition($position)
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: Place.self) { geometry in
      Place(
        isAtEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - 40,
        isNearTop: geometry.visibleRect.minY < 2 * geometry.containerSize.height)
    } action: { _, place in
      isNearTop = place.isNearTop
      Task { await model.moved(toEnd: place.isAtEnd) }
    }
    .onScrollGeometryChange(for: CGFloat.self) {
      $0.contentOffset.y + $0.contentInsets.top
    } action: { _, top in
      scrolled.top = top
    }
    // The keyboard, or a longer text in the field, covers no message that was in sight at the bottom.
    .onScrollGeometryChange(for: CGFloat.self) {
      $0.visibleRect.height
    } action: { _, _ in
      if isResting, model.isAtEnd { position.scrollTo(edge: .bottom) }
    }
    .onScrollPhaseChange { _, phase in
      isResting = phase == .idle
      Task { await model.moving(phase != .idle) }
    }
    .onChange(of: model.jumps) { position.scrollTo(edge: .bottom) }
    .accessibilityIdentifier("conversation")
    .overlay { if !model.isLoaded { LatePlanet() } }
    .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
    .navigationTitle(Text(verbatim: people.title(of: model.conversation, named: model.subject)))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement: .topBarTrailing) { peopleButton } }
    .toolbar(.hidden, for: .tabBar)
    .task { await model.run() }
    .task(id: model.messages.changes) { await model.read() }
    // While the person pauses, so that a crash loses little.
    .task(id: model.text) {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { await model.keepDraft() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { Task { await model.keepDraft() } }
    }
    .onAppear {
      isResting = true
      people.show(model.conversation.people)
    }
    .onDisappear { Task { await model.disappeared() } }
  }

  private var people: MessagePeople { model.messages.people }
  private var writer: AccountWriter { model.messages.session.writer }

  // MARK: - Parts

  /// Above the oldest message: loading, or a tap for more.
  @ViewBuilder private var top: some View {
    if model.isLoaded {
      if model.hasOlder {
        LoadingPlanet(size: .small).frame(maxWidth: .infinity, minHeight: 44)
          .task(id: isNearTop && isResting ? model.shown.count : 0) {
            if isNearTop, isResting { await model.showOlder() }
          }
      } else if model.canWrite {
        OlderMessagesRow(model: model.messages, isInSight: isNearTop)
      }
    }
  }

  /// Who it is with: one person's profile, or everybody of a group.
  @ViewBuilder private var peopleButton: some View {
    let everybody = model.conversation.people
    if model.conversation.isGroup {
      Menu(
        String(localized: "conversation.people", defaultValue: "People", comment: "The people of a group conversation"),
        systemImage: "person.2"
      ) {
        ForEach(everybody, id: \.self) { person in
          Button {
            openAuthor.handler(person)
          } label: {
            Text(verbatim: people.name(of: person))
          }
        }
      }
      .accessibilityIdentifier("conversation.people")
    } else if let person = everybody.first {
      Button("Profile", systemImage: "person.crop.circle") { openAuthor.handler(person) }
        .accessibilityIdentifier("conversation.profile")
    }
  }

  private var bottom: some View {
    VStack(spacing: 8) {
      // Above the field, not over it as on other screens.
      if writer.wantsBanner || writer.remote.relayWaits {
        WriterBanner(writer: writer, tellsOfRelays: true).padding(.horizontal, 12)
      }
      if model.held > 0 {
        Button {
          Task { await model.showNewest() }
        } label: {
          FloatingPill { Label("\(model.held) new messages", systemImage: "arrow.down") }.reachesForTaps()
        }
        .buttonStyle(.quiet(.inLine))
        .padding(-Tap.reach)
        .accessibilityIdentifier("conversation.newest")
      }
      if model.canWrite {
        MessageField(model: model)
      } else {
        Label(
          "This account is read-only. Reading and writing messages needs its private key or a signer.",
          systemImage: "lock"
        )
        .font(.role(.detail))
        .foregroundStyle(.textSecondary)
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(.bar)
        .accessibilityIdentifier("conversation.readOnly")
      }
    }
  }
}

/// The field a message is written in, and its send button.
private struct MessageField: View {
  @Bindable var model: ConversationModel

  var body: some View {
    HStack(alignment: .bottom, spacing: 8) {
      TextField("Message", text: $model.text, axis: .vertical)
        .lineLimit(1...6)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.control, in: .rect(cornerRadius: Corner.bubble))
        .accessibilityIdentifier("conversation.text")
      Button {
        Task { await model.send() }
      } label: {
        // As high as the field is with one line.
        Label("Send", systemImage: "arrow.up.circle.fill").labelStyle(.iconOnly)
          .font(.system(size: 32))
          .symbolRenderingMode(.palette)
          .foregroundStyle(.white, .accentFill)
          .frame(width: Tap.usual.side, height: 40)
          .contentShape(.rect)
      }
      .buttonStyle(.main(.inLine))
      .disabled(!model.canSend)
      .accessibilityIdentifier("conversation.send")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.bar)
  }
}

/// All of a long message, on a sheet over its conversation: a bubble that grew would move what is read.
struct WholeMessageView: View {
  let text: String
  let writer: String
  let people: MessagePeople
  let open: (URL) -> OpenURLAction.Result
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        MessageText(text: text, people: people, open: open)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
          .accessibilityIdentifier("message.whole")
      }
      .navigationTitle(Text(verbatim: writer))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("message.done")
        }
      }
    }
  }
}
