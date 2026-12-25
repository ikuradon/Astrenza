import RelayCore
import SwiftUI
import Sync

/// The settings of the account shown: its key, and how it syncs (the two budgets, the read mode, mobile data mode and the
/// bootstrap relays, checked as they are edited, `SettingsModel`), saved through the session, which decides what a change
/// restarts. And the accounts of this device.
struct SettingsView: View {
  let app: AppModel
  @Bindable var model: SettingsModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      NotSentSection(writer: model.session.writer)
      PrivateKeySection(model: model.privateKey)
      Section {
        NavigationLink("Your relays") { OwnRelaysView(model: model.ownRelays) }
          .accessibilityIdentifier("settings.ownRelays")
        NavigationLink("Message relays") { OwnRelaysView(model: model.messageRelays) }
          .accessibilityIdentifier("settings.messageRelays")
      } footer: {
        Text("Where you post, where others reach you, and where they send you messages. Every app you use reads this.")
      }
      AccountsSection(app: app)
      budgetSection
      ReadModeSection(model: model)
      mobileDataSection
      bootstrapSection
      FoldingSection(model: model)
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
      Section {
        NavigationLink("Tabs") { TabOrderView(order: app.tabOrder) }
          .accessibilityIdentifier("settings.tabs")
        DateFormatPicker()
        NavigationLink("App icon") { AppIconView() }
          .accessibilityIdentifier("settings.appIcon")
        MediaServerLink(model: model.session.mediaServer)
        if model.session.writer.canWrite {
          NavigationLink("Upload server") { PictureServerView(writer: model.session.writer) }
            .accessibilityIdentifier("settings.pictureServer")
          DescriptionReminderToggle()
        }
        ZapSettingsLink(writer: model.session.writer)
        LanguageLink()
        NavigationLink("Storage") { StorageView(app: app, model: app.storage) }
          .accessibilityIdentifier("settings.storage")
        NavigationLink("Data use") { DataUseView(model: app.dataUse) }
          .accessibilityIdentifier("settings.dataUse")
        NavigationLink("Relay diagnostics") { DiagnosticsView(session: model.session) }
          .accessibilityIdentifier("settings.diagnostics")
        NavigationLink("Licences") { LicencesView() }
          .accessibilityIdentifier("settings.licences")
      }
    }
    .navigationTitle("Settings")
    .navigationBarTitleDisplayMode(.inline)
    .signerBanner(model.session.writer.remote)
    .sheet(item: Bindable(model.privateKey).connecting) { SignerConnectView(model: $0) }
    .task { await app.refreshAccounts() }
    .task { await model.findOwnRelays() }
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        Button("Done") { dismiss() }
          .accessibilityIdentifier("settings.done")
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { Task { await model.save() } }
          .disabled(!model.canSave)
          .accessibilityHint(model.saveHint ?? "")
          .accessibilityIdentifier("settings.save")
      }
      if model.hasChanges {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Revert") { model.revert() }
            .accessibilityIdentifier("settings.revert")
        }
      }
    }
  }

  private var budgetSection: some View {
    Section {
      Stepper(value: $model.draft.outboxBudget, in: model.outboxBudgetRange) {
        LabeledContent("Relay budget", value: "\(model.draft.outboxBudget)")
      }
      .accessibilityIdentifier("settings.outboxBudget")
      Stepper(value: $model.draft.mobileDataBudget, in: model.mobileDataBudgetRange) {
        LabeledContent("Mobile data budget", value: "\(model.draft.mobileDataBudget)")
      }
      .accessibilityIdentifier("settings.mobileDataBudget")
    } header: {
      Text("Relays read")
    } footer: {
      Text(
        """
        The most relays the home timeline reads from: your follows' relays and your own read relays. Defaults: \
        \(SettingsModel.defaults.outboxBudget), and \(SettingsModel.defaults.mobileDataBudget) in mobile data mode. \
        The mobile data budget cannot exceed the relay budget.
        """)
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
      let normal = model.draft.outboxBudget
      let mobile = model.draft.mobileDataBudget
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
      NewRelayField(model: model)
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
        .accessibilityLabel("New bootstrap relay")
        .accessibilityIdentifier("settings.newRelay")
      Button("Add") { model.addRelay() }
        .buttonStyle(.borderless)
        .disabled(model.newRelay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("settings.addRelay")
    }
  }
}
