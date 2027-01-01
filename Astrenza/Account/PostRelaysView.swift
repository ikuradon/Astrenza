import NostrKit
import RelayCore
import SwiftUI
import SyncCore

/// "Relays" in a post's menu: every relay known for it with how it stands there, asking them, trying again, and sending
/// the post on to those that lack it.
struct PostRelaysView: View {
  @State private var model: PostRelaysModel
  @Environment(\.dismiss) private var dismiss

  init(post: EventID, writer: AccountWriter) {
    _model = State(initialValue: PostRelaysModel(post: post, writer: writer))
  }

  var body: some View {
    NavigationStack {
      List {
        relays
        actions
      }
      .navigationTitle("Relays")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("postRelays.done")
        }
      }
    }
    .task { await model.open() }
  }

  private var relays: some View {
    let lines = model.lines
    return Section {
      if lines.isEmpty { Text("No relay is known for this post.").foregroundStyle(.secondary) }
      ForEach(lines) { PostRelayRow(line: $0, model: model) }
      if model.reach == .open { NewPostRelayField(model: model) }
      if let problem = model.problem {
        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          .accessibilityIdentifier("postRelays.problem")
      }
    } header: {
      // Not "1 of 3": a relay that was not asked may have it too.
      let having = lines.count { $0.standing == .has }
      if having > 0 { Text("\(having) relays have this post").accessibilityIdentifier("postRelays.count") }
    } footer: {
      switch model.reach {
      case .open: Text("Picked relays get the post when you broadcast it, up to \(Broadcast.relayLimit) at once.")
      case .ownRelays: Text("This post is protected, so it is sent to your own relays only.")
      case .authorOnly: Text("Only its author can send this post to more relays.")
      case .notStored: Text("This post is not stored on this device, so it cannot be sent on.")
      case .unknown: EmptyView()
      }
    }
  }

  private var actions: some View {
    let (picked, missed) = (model.picked, model.missed)
    return Section {
      if model.canBroadcast {
        Button {
          Task { await model.broadcast() }
        } label: {
          Label(
            picked.isEmpty ? "Broadcast" : "Broadcast to \(picked.count) relays",
            systemImage: "dot.radiowaves.left.and.right")
        }
        .disabled(picked.isEmpty)
        .listItemTint(picked.isEmpty ? .fixed(.secondary) : nil)
        .foregroundStyle(picked.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        .accessibilityIdentifier("postRelays.broadcast")
        if !missed.isEmpty {
          Button {
            Task { await model.tryAgain() }
          } label: {
            Label("Try again", systemImage: "arrow.clockwise")
          }
          .accessibilityIdentifier("postRelays.retry")
        }
      }
      Button {
        Task { await model.check() }
      } label: {
        Label(model.asking.isEmpty ? "Check" : "Checking…", systemImage: "magnifyingglass")
      }
      .disabled(!model.asking.isEmpty || model.lines.isEmpty)
      .accessibilityIdentifier("postRelays.check")
    } footer: {
      Text("Check asks each relay whether it has the post. A broadcast sends it as its author signed it.")
    }
  }
}

/// One relay: how the post stands there, and whether a broadcast goes to it.
private struct PostRelayRow: View {
  let line: PostRelaysModel.Line
  let model: PostRelaysModel
  @ScaledMetric private var symbolWidth = 22

  var body: some View {
    if model.canPick(line) {
      let isPicked = model.isPicked(line)
      Button {
        model.toggle(line)
      } label: {
        HStack {
          content
          Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
            .imageScale(.large)
            .foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isPicked ? .isSelected : [])
      .accessibilityIdentifier("postRelays.relay")
    } else {
      content
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("postRelays.relay")
    }
  }

  private var content: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      // The planet lies where the symbol stands: it has no baseline of its own. VoiceOver hears it, as the words beside
      // it are those from before the relay was asked.
      let isAsked = model.asking.contains(line.relay)
      Image(systemName: line.standing.symbol)
        .foregroundStyle(line.standing.color)
        .opacity(isAsked ? 0 : 1)
        .accessibilityHidden(true)
        .overlay { if isAsked { LoadingPlanet(size: .small) } }
        .frame(width: symbolWidth)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: line.relay.shownAddress).fixedSize(horizontal: false, vertical: true)
        Text(line.standing.title).font(.footnote).foregroundStyle(.secondary)
        if let reason = line.reason {
          Text(verbatim: reason.text).font(.footnote).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct NewPostRelayField: View {
  @Bindable var model: PostRelaysModel

  var body: some View {
    HStack {
      TextField("wss://relay.example.com", text: $model.typed)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .submitLabel(.done)
        .onSubmit { model.add() }
        .holdsWriting(!model.typed.isEmpty)
        .accessibilityLabel("Another relay")
        .accessibilityIdentifier("postRelays.new")
      Button("Add") { model.add() }
        .buttonStyle(.borderless)
        .disabled(model.typed.isEmpty)
        .accessibilityIdentifier("postRelays.add")
    }
  }
}

extension PostRelaysModel.Standing {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .has: "Has the post"
    case .waiting: "Waiting for its answer"
    case .triedAgain: "No answer yet. It is tried again."
    case .limited: "Takes no more for the moment. It is tried again."
    case .refused: "Refused the post"
    case .silent: "No answer"
    case .lacks: "Does not have the post"
    case .notAsked: "Not asked yet"
    case .mayNotBeAsked: "Not asked, because only your relays are read"
    }
  }

  fileprivate var symbol: String {
    switch self {
    case .has: "checkmark.circle.fill"
    case .waiting, .triedAgain, .limited: "hourglass"
    case .refused: "xmark.circle.fill"
    case .silent: "exclamationmark.triangle.fill"
    case .lacks: "minus.circle"
    case .notAsked, .mayNotBeAsked: "questionmark.circle"
    }
  }

  fileprivate var color: Color {
    switch self {
    case .has: .green
    case .refused: .red
    case .silent: .orange
    default: .secondary
    }
  }
}

extension RelayURL {
  /// The whole address without what every one of them begins with: a path tells two relays of one host apart.
  var shownAddress: String {
    Self.displayForm(of: string.hasPrefix("wss://") ? String(string.dropFirst(6)) : string)
  }
}
