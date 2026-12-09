import SwiftUI
import Sync

/// The sync settings: the two budgets, the read mode, mobile data mode and the bootstrap relays, checked as they are
/// edited. Saving restarts the sync, except for a changed mobile data mode, which applies at once.
struct SettingsView: View {
  @Bindable var model: SettingsModel
  let useAnotherAccount: () async -> Void

  var body: some View {
    Form {
      Section("Relays read") {
        Stepper("Relay budget: \(model.draft.outboxBudget)", value: $model.draft.outboxBudget, in: 1...64)
          .accessibilityIdentifier("settings.outboxBudget")
        Stepper(
          "Mobile data budget: \(model.draft.mobileDataBudget)", value: $model.draft.mobileDataBudget, in: 1...64)
        Picker("Read from", selection: $model.draft.mode) {
          Text("Follows' relays (outbox)").tag(SyncSettings.Mode.outbox)
          Text("My relays only").tag(SyncSettings.Mode.ownRelays)
        }
      }
      Section {
        Picker("Mobile data mode", selection: $model.draft.mobileDataMode) {
          Text("Automatic").tag(SyncSettings.MobileDataMode.automatic)
          Text("On").tag(SyncSettings.MobileDataMode.on)
          Text("Off").tag(SyncSettings.MobileDataMode.off)
        }
      } footer: {
        Text("Automatic uses the mobile data budget on cellular, a hotspot or Low Data Mode.")
      }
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
      Section {
        NavigationLink("Relay diagnostics") { DiagnosticsView(session: model.session) }
        Button("Use another account", role: .destructive) { Task { await useAnotherAccount() } }
      }
    }
    .navigationTitle("Settings")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { Task { await model.save() } }
          .disabled(!model.canSave)
          .accessibilityIdentifier("settings.save")
      }
      ToolbarItem(placement: .cancellationAction) {
        Button("Revert") { model.revert() }.disabled(!model.hasChanges)
      }
    }
  }

  private var bootstrapSection: some View {
    Section {
      ForEach(Array(model.draft.bootstrapRelays.enumerated()), id: \.offset) { _, relay in
        Text(relay).font(.callout.monospaced())
      }
      .onDelete { model.removeRelays(at: $0) }
      HStack {
        TextField("wss://relay.example.com", text: $model.newRelay)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .onSubmit { model.addRelay() }
          .accessibilityIdentifier("settings.newRelay")
        Button("Add") { model.addRelay() }
          .disabled(model.newRelay.trimmingCharacters(in: .whitespaces).isEmpty)
          .accessibilityIdentifier("settings.addRelay")
      }
      Button("Restore the default relays") { model.restoreDefaultRelays() }
    } header: {
      Text("Bootstrap relays")
    } footer: {
      Text("Used to find the account and as the route for follows without a relay list.")
    }
  }
}
