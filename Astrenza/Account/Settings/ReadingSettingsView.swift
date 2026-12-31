import RelayCore
import SwiftUI
import Sync

/// "Reading and data": how the account syncs (the read mode, a limit of the relays, mobile data mode and the
/// bootstrap relays, checked as they are edited, `SettingsModel`). Nothing counts before Save, since the session may restart for it.
/// Going back loses nothing: the row that leads here then says that something is not saved.
struct ReadingSettingsView: View {
  @Bindable var model: SettingsModel

  var body: some View {
    ScrollViewReader { proxy in
      Form {
        ReadModeSection(model: model)
        if model.draft.mode == .outbox { namedRelaysSection }
        budgetSection
        mobileDataSection
        bootstrapSection
        if !model.problems.isEmpty {
          Section("Cannot save yet") {
            ForEach(model.problems, id: \.self) { problem in
              Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
          }
          .accessibilityIdentifier("settings.problems")
        }
        if let error = model.saveError {
          Section { Text(error).foregroundStyle(.red) }
        }
      }
      // The reason pushes the field down, under the keyboard that stays up for it.
      .onChange(of: model.relayRefusal) { _, refusal in
        if refusal != nil { withAnimation { proxy.scrollTo(NewRelayField.place, anchor: .bottom) } }
      }
    }
    .navigationTitle("Reading and data")
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.findOwnRelays() }
    .toolbar {
      if model.hasChanges {
        ToolbarItem(placement: .topBarTrailing) {
          RevertButton { model.revert() }
            .accessibilityIdentifier("settings.revert")
        }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { Task { await model.save() } }
          .disabled(!model.canSave)
          .accessibilityHint(model.saveHint ?? "")
          .accessibilityIdentifier("settings.save")
      }
    }
  }

  /// With "My relays only" none of them is asked anyway.
  private var namedRelaysSection: some View {
    Section {
      Toggle("Ask relays named in posts", isOn: $model.draft.asksNamedRelays)
        .accessibilityIdentifier("settings.asksNamedRelays")
    } footer: {
      Text(
        """
        A post that quotes or answers another one can name a relay that has it, and so can the address of a post or a \
        list. That relay sees this device's IP address when it is asked. When this is off, it is not asked, and some \
        posts and lists are not found.
        """)
    }
  }

  private var budgetSection: some View {
    Section {
      Toggle("Limit relays", isOn: $model.draft.limitsRelays.animation())
        .accessibilityIdentifier("settings.limitsRelays")
      if model.draft.limitsRelays {
        Stepper(value: $model.draft.outboxBudget, in: model.outboxBudgetRange) {
          LabeledContent("Relay budget", value: "\(model.draft.outboxBudget)")
        }
        .accessibilityIdentifier("settings.outboxBudget")
        Stepper(value: $model.draft.mobileDataBudget, in: model.mobileDataBudgetRange) {
          LabeledContent("Mobile data budget", value: "\(model.draft.mobileDataBudget)")
        }
        .accessibilityIdentifier("settings.mobileDataBudget")
      }
    } header: {
      Text("Relays read")
    } footer: {
      budgetFooter
    }
  }

  @ViewBuilder private var budgetFooter: some View {
    switch (model.draft.mode, model.draft.limitsRelays) {
    case (.outbox, false):
      Text("Reads as many relays as it takes to find everybody you follow on two of theirs, on mobile data too.")
    case (.outbox, true):
      Text(
        """
        The most relays the home timeline reads from: your follows' relays and your own read relays. With a limit, \
        some people are read from one relay only, or from none, and posts of theirs can be missing.
        """)
    case (.ownRelays, false):
      Text(
        """
        Asks up to \(SettingsModel.defaults.outboxBudget) of your read relays, and up to \
        \(SettingsModel.defaults.mobileDataBudget) in mobile data mode.
        """)
    case (.ownRelays, true):
      Text("The most of your read relays the home timeline asks. What only the others have is missing.")
    }
  }

  private var mobileDataSection: some View {
    Section {
      Picker("Mobile data mode", selection: $model.draft.mobileDataMode) {
        Text("Automatic").tag(SyncSettings.MobileDataMode.automatic)
        Text("On").tag(SyncSettings.MobileDataMode.on)
        Text("Off").tag(SyncSettings.MobileDataMode.off)
      }
      .accessibilityIdentifier("settings.mobileDataMode")
    } footer: {
      if model.draft.limitsRelays || model.draft.mode == .ownRelays {
        limitedMobileData
      } else {
        mobileData
      }
    }
  }

  /// Without a limit mobile data mode changes no number of relays; only Low Data Mode and Low Power Mode do.
  @ViewBuilder private var mobileData: some View {
    switch model.draft.mobileDataMode {
    case .automatic:
      Text(
        """
        On cellular, a hotspot or in Low Data Mode, the app loads less by itself, such as pictures and posts you \
        missed. It reads as many relays as on Wi-Fi, but at most \(SettingsModel.defaults.mobileDataBudget) in Low \
        Data Mode or Low Power Mode.
        """)
    case .on:
      Text(
        """
        Loads less by itself on every network, such as pictures and posts you missed. It reads as many relays as \
        without it, but at most \(SettingsModel.defaults.mobileDataBudget) in Low Data Mode or Low Power Mode.
        """)
    case .off:
      Text(
        """
        Loads the same on every network, cellular included. Only in Low Data Mode or Low Power Mode it reads from \
        at most \(SettingsModel.defaults.outboxBudget) relays.
        """)
    }
  }

  @ViewBuilder private var limitedMobileData: some View {
    let limits = model.draft.limitsRelays ? model.draft : SettingsModel.defaults
    let normal = limits.outboxBudget
    let mobile = limits.mobileDataBudget
    switch model.draft.mobileDataMode {
    case .automatic:
      Text(
        """
        Reads from at most \(mobile) relays on cellular, a hotspot or in Low Data Mode, and up to \(normal) \
        elsewhere.
        """)
    case .on:
      Text("Always reads from at most \(mobile) relays, on every network.")
    case .off:
      Text("Reads from up to \(normal) relays on every network, cellular included.")
    }
  }

  private var bootstrapSection: some View {
    Section {
      ForEach(Array(model.draft.bootstrapRelays.enumerated()), id: \.offset) { index, relay in
        BootstrapRelayRow(relay: relay, canRemove: model.canRemoveRelays) { model.removeRelay(at: index) }
      }
      // Above the field: the keyboard stays up for the entry to be corrected, and on a short screen it covers the rows
      // below the field.
      if let refusal = model.relayRefusal {
        Label(refusal, systemImage: "xmark.octagon")
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("settings.relayRefusal")
      }
      NewRelayField(model: model).id(NewRelayField.place)
      Button("Restore the default relays") { model.restoreDefaultRelays() }
        .disabled(model.draft.bootstrapRelays == SettingsModel.defaults.bootstrapRelays)
        .accessibilityIdentifier("settings.restoreRelays")
    } header: {
      Text("Bootstrap relays")
    } footer: {
      switch model.draft.mode {
      case .outbox:
        Text(
          """
          Used to find accounts and relay lists, and to read follows who have no relay list. Index relays only \
          answer lookups. At least one relay stays in the list.
          """)
      case .ownRelays:
        Text(
          """
          Used to find an account you add, and your own relay list while this device does not know it. At least one \
          relay stays in the list.
          """)
      }
    }
  }
}

/// One bootstrap relay with its remove button, which is off for the last relay left.
private struct BootstrapRelayRow: View {
  let relay: String
  let canRemove: Bool
  let remove: () -> Void

  var body: some View {
    let index = SettingsModel.isIndexRelay(relay)
    // A stored entry the relay rule refuses can hold a bidi control, which would reorder the row's text.
    let shown = RelayURL.displayForm(of: relay)
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 2) {
        Text(shown).font(.callout.monospaced())
        if index {
          Text("Index relay").font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("settings.relay")
      // A borderless button: in a form, a plain one makes the whole row its tap target.
      Button(role: .destructive, action: remove) {
        Label("Remove \(shown)", systemImage: "minus.circle.fill").labelStyle(.iconOnly)
      }
      .buttonStyle(.borderless)
      .disabled(!canRemove)
      .accessibilityIdentifier("settings.removeRelay")
    }
  }
}

/// The field a relay is typed into, with its add button: side by side, or one above the other at an accessibility
/// text size, where the two do not fit on one line of a phone.
private struct NewRelayField: View {
  static let place = "newRelay"

  @Bindable var model: SettingsModel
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
        .onSubmit { model.addRelay() }
        .holdsWriting(!model.newRelay.isEmpty)
        .accessibilityLabel("New bootstrap relay")
        .accessibilityIdentifier("settings.newRelay")
      Button("Add") { model.addRelay() }
        .buttonStyle(.borderless)
        .disabled(model.newRelay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("settings.addRelay")
    }
  }
}
