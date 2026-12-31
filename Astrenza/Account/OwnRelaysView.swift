import Compose
import NostrKit
import RelayCore
import SwiftUI

/// The settings' "Your relays": the account's own relay list (NIP-65), each relay with what it is for; and "Message
/// relays", the list of where it takes direct messages (NIP-17). Nothing is written before Save, and then the whole as
/// one change.
struct OwnRelaysView: View {
  let model: OwnRelaysModel
  /// The row that leads here says that a change is not saved. Without one, going back would look like saving, and Save and
  /// Revert are the two ways out.
  var keepsChanges = false

  var body: some View {
    Form {
      relays
      if let problem = model.listProblem ?? model.problem?.message {
        Section {
          Label(problem, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.red)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("relays.problem")
        }
      }
      RelayAdviceSection(model: model)
    }
    .disabled(model.isSaving)
    .holdsWriting(model.isEdited || model.isSaving)
    .navigationTitle(model.list == .posts ? "Your relays" : "Message relays")
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(model.isEdited && !keepsChanges)
    .toolbar { if model.writer.canWrite { buttons } }
    .task { await model.open() }
    .signerBanner(model.writer.remote)
  }

  private var relays: some View {
    Section {
      if model.isOpen, model.relays.isEmpty { Text("No relays yet").foregroundStyle(.secondary) }
      ForEach(model.relays, id: \.url) { OwnRelayRow(relay: $0, model: model) }
      if model.writer.canWrite {
        // Above the field: the keyboard covers what is below it.
        if let refusal = model.refusal {
          Label(refusal, systemImage: "xmark.octagon")
            .foregroundStyle(.red)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("relays.refusal")
        }
        NewOwnRelayField(model: model)
      } else {
        Label("This account is read-only. Changing its relays needs its private key or a signer.", systemImage: "lock")
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("relays.readOnly")
      }
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        if model.list == .messages {
          Text(
            """
            Whoever writes to you sends it to these relays. They see that a message is for you, never what it says. \
            Who wrote it only a relay learns that wants its senders to sign in. One to three are enough; pick some \
            that hand messages only to their reader.
            """)
          if model.writer.canWrite, model.isOpen, model.shown.isEmpty, !model.relays.isEmpty {
            Text("These are offered from the relays you read from. Nobody can write to you before you save.")
          }
        } else {
          Text(
            """
            Your posts go to the relays for writing, and others look for them there. Replies and mentions reach you \
            on the relays for reading. Two to four of each are enough.
            """)
        }
        if model.list == .posts, model.writer.canWrite, model.isOpen, model.shown.isEmpty {
          Text(
            """
            No relay list of this account was found. A first one is saved only when every bootstrap relay answers that \
            there is none. They are listed in Settings, under Reading and data.
            """)
        }
      }
    }
  }

  @ToolbarContentBuilder private var buttons: some ToolbarContent {
    if model.isEdited {
      ToolbarItem(placement: .topBarTrailing) {
        RevertButton { model.revert() }
          .disabled(model.isSaving)
          .accessibilityIdentifier("relays.revert")
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      Button {
        Task { await model.save() }
      } label: {
        if model.isSaving { ProgressView() } else { Text("Save") }
      }
      .disabled(!model.canSave)
      .accessibilityHint(model.listProblem ?? "")
      .accessibilityIdentifier("relays.save")
    }
  }
}

/// One relay: its address, what it is for, and its remove button.
private struct OwnRelayRow: View {
  let relay: RelayListEntry
  let model: OwnRelaysModel

  var body: some View {
    // Another app's entry can hold a bidi control, which would reorder the row's text.
    let shown = RelayURL.displayForm(of: relay.url)
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: shown)
          .font(.callout.monospaced())
          // Whole at every text size: a cut address could be another relay's.
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("relays.relay")
        if !OwnRelays.isUsable(relay) {
          Text("Astrenza cannot use this one").font(.caption).foregroundStyle(.secondary)
        }
        if model.list == .messages {
          EmptyView()
        } else if model.writer.canWrite {
          Menu {
            Picker("Use of \(shown)", selection: Binding(get: { RelayUse(relay) }, set: { model.use(relay, for: $0) }))
            {
              ForEach(RelayUse.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
          } label: {
            // Not a menu picker's own label: at a large text size that takes two lines in a row with room for one.
            HStack(spacing: 4) {
              Text(RelayUse(relay).title).multilineTextAlignment(.leading)
              Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
          }
          .accessibilityLabel("Use of \(shown)")
          .accessibilityValue(Text(RelayUse(relay).title))
          .accessibilityIdentifier("relays.use")
        } else {
          Text(RelayUse(relay).title).font(.footnote).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if model.writer.canWrite {
        // A borderless button: in a form, a plain one makes the whole row its tap target.
        Button(role: .destructive) {
          model.remove(relay)
        } label: {
          Label("Remove \(shown)", systemImage: "minus.circle.fill").labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("relays.remove")
      }
    }
  }
}

/// The field an address is typed into, with its add button; one above the other at an accessibility text size.
private struct NewOwnRelayField: View {
  @Bindable var model: OwnRelaysModel
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    layout {
      TextField("wss://relay.example.com", text: $model.newRelay)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .submitLabel(.done)
        .onSubmit { model.add() }
        .accessibilityLabel("New relay")
        .accessibilityIdentifier("relays.new")
      Button("Add") { model.add() }
        .buttonStyle(.borderless)
        .disabled(!model.hasTypedRelay)
        .accessibilityIdentifier("relays.add")
    }
  }
}

extension RelayUse {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .both: "Read and write"
    case .read: "Read only"
    case .write: "Write only"
    }
  }
}
