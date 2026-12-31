import Compose
import SwiftUI

/// The editor of the account's profile (docs/spec.md, "Profile and relays"): a sheet over the account's own profile. A
/// save that fails leaves it open with the reason and everything typed.
struct ProfileEditorView: View {
  @State private var model: ProfileEditorModel
  @State private var asksToDiscard = false
  @State private var saving: Task<Void, Never>?
  @FocusState private var focus: ProfileFields.Field?
  @Environment(\.dismiss) private var dismiss

  init(writer: AccountWriter) {
    _model = State(initialValue: ProfileEditorModel(writer: writer))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if model.hasDisplayName { row(.displayName) }
          row(.name)
          row(.about)
        }
        Section("Pictures") {
          row(.picture)
          row(.banner)
        }
        Section("Addresses") {
          row(.website)
          row(.nip05)
          row(.lightning)
        }
      }
      .disabled(!model.isOpen || model.isSaving)
      .safeAreaInset(edge: .bottom) {
        if let problem = model.problem {
          BottomBanner(problem.message, systemImage: "exclamationmark.triangle")
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("editor.problem")
        }
      }
      .signerInset(model.writer.remote)
      .navigationTitle(
        String(
          localized: "editor.title", defaultValue: "Edit profile",
          comment: "The title of the screen that edits the profile, between two buttons")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { buttons }
    }
    .interactiveDismissDisabled(model.hasChanges || model.isSaving)
    .holdsWriting(model.hasChanges || model.isSaving)
    .task { await model.open() }
    .onChange(of: focus) { left, _ in
      if let left { model.check(left) }
    }
    .onChange(of: model.problem) { _, problem in
      if let problem { AccessibilityNotification.Announcement(problem.message).post() }
    }
  }

  private func row(_ field: ProfileFields.Field) -> some View {
    ProfileEditorRow(field: field, text: $model.fields[field], problem: model.problems[field], focus: $focus)
  }

  @ToolbarContentBuilder private var buttons: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Cancel", role: .cancel) {
        // While a remote signer is waited for, this ends the waiting only: what was typed stays.
        if model.isSaving { saving?.cancel() } else if model.hasChanges { asksToDiscard = true } else { dismiss() }
      }
      .disabled(model.isSaving && !model.writer.remote.isWaiting)
      .accessibilityIdentifier("editor.cancel")
      .confirmationDialog("Discard your changes?", isPresented: $asksToDiscard, titleVisibility: .visible) {
        Button("Discard changes", role: .destructive) { dismiss() }
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      Button {
        saving = Task {
          if let field = await model.save() {
            focus = field
            if let problem = model.problems[field] {
              AccessibilityNotification.Announcement(problem.message).post()
            }
          }
          if model.isSaved { dismiss() }
        }
      } label: {
        if model.isSaving { ProgressView() } else { Text("Save") }
      }
      .buttonStyle(.glassProminent)
      .tint(.accentFill)
      .disabled(!model.canSave)
      .accessibilityIdentifier("editor.save")
    }
  }
}

/// A field under its name, with what is wrong with it.
private struct ProfileEditorRow: View {
  let field: ProfileFields.Field
  @Binding var text: String
  let problem: ProfileFields.Problem?
  let focus: FocusState<ProfileFields.Field?>.Binding

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(field.title).font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(
        field.title, text: $text, prompt: Text(verbatim: field.example), axis: field == .about ? .vertical : .horizontal
      )
      .lineLimit(field == .about ? 3...10 : 1...1)
      .focused(focus, equals: field)
      .textInputAutocapitalization(field.isAddress ? .never : nil)
      .autocorrectionDisabled(field != .about)
      .keyboardType(field.keyboard)
      .accessibilityLabel(field.title)
      .accessibilityIdentifier("editor.\(field.rawValue)")
      if let problem {
        Label(problem.message, systemImage: "xmark.octagon")
          .font(.footnote)
          .foregroundStyle(.red)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("editor.\(field.rawValue).problem")
      }
    }
  }
}

extension ProfileFields.Field {
  fileprivate var title: LocalizedStringKey {
    switch self {
    case .displayName: "Display name"
    case .name: "Name"
    case .about: "About"
    case .picture: "Picture address"
    case .banner: "Header image address"
    case .website: "Website"
    case .nip05: "NIP-05 address"
    case .lightning: "Lightning address"
    }
  }

  fileprivate var example: String {
    switch self {
    case .displayName, .name, .about: ""
    case .picture, .banner, .website: "https://"
    case .nip05, .lightning: "name@example.com"
    }
  }

  fileprivate var keyboard: UIKeyboardType {
    switch self {
    case .displayName, .name, .about: .default
    case .picture, .banner, .website: .URL
    case .nip05, .lightning: .emailAddress
    }
  }
}
