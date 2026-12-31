import Pictures
import SwiftUI

/// Where the account's pictures go (docs/spec.md, "Pictures in a post"): named here, unless the account has a list of its
/// own. No server is suggested, since whoever runs it gets every picture. In the settings, and over the composer when a
/// post with pictures has nowhere to send them.
struct PictureServerView: View {
  /// State, since the composer makes one with each drawing of its sheet: the first stays.
  @State var model: PictureServerModel
  /// The row that leads here says that the address is not saved.
  var keepsChanges = false
  /// Told when an address was saved.
  var saved: () -> Void = {}
  @FocusState private var isTyping: Bool

  var body: some View {
    Form {
      if case .list(let server) = model.choice {
        Section {
          Text(verbatim: server.name).accessibilityIdentifier("pictureServer.listed")
        } header: {
          Text("Server")
        } footer: {
          Text(
            """
            The first on your account's own list of picture servers, which another app keeps. Change it there. \
            \(Self.explanation)
            """)
        }
      } else {
        Section {
          TextField("pictures.example.com", text: $model.address)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.done)
            .focused($isTyping)
            .onSubmit(save)
            .accessibilityLabel("Server address")
            .accessibilityIdentifier("pictureServer.address")
          if let problem = model.problem {
            Label(problem, systemImage: "xmark.octagon")
              .foregroundStyle(.red)
              .accessibilityIdentifier("pictureServer.problem")
          }
        } header: {
          Text("Server address")
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text("Relays keep no pictures. Yours go to a Blossom server, and you choose which: Astrenza suggests none.")
            Text(Self.explanation)
            if model.isListUnknown {
              Text(
                "Your relays did not say whether your account has a list of picture servers. If it has, the list counts."
              )
              .accessibilityIdentifier("pictureServer.listUnknown")
            }
          }
        }
      }
    }
    .navigationTitle("Upload server")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if keepsChanges, model.isEdited {
        ToolbarItem(placement: .topBarTrailing) {
          RevertButton { model.revert() }
            .accessibilityIdentifier("pictureServer.revert")
        }
      }
      if !model.isListed {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", action: save)
            .disabled(!model.isEdited)
            .accessibilityIdentifier("pictureServer.save")
        }
      }
    }
    .holdsWriting(model.isEdited)
    // Return put the keyboard away, and there is something to correct.
    .onChange(of: model.problem) { if model.problem != nil { isTyping = true } }
    .task {
      await model.open()
      if model.choice == nil { isTyping = true }
      await model.findList()
    }
  }

  private static let explanation = String(
    localized: """
      Whoever runs the server sees every picture you post, your account and your IP address, and decides how long a \
      picture stays.
      """)

  private func save() {
    guard model.save() else { return }
    isTyping = false
    saved()
  }
}
