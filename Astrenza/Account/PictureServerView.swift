import Pictures
import SwiftUI

/// Where the account's pictures go (docs/spec.md, "Pictures in a post"): named here, unless the account has a list of its
/// own. No server is suggested, since whoever runs it gets every picture. In the settings, and over the composer when a
/// post with pictures has nowhere to send them.
struct PictureServerView: View {
  let writer: AccountWriter
  /// Told when an address was saved.
  var saved: () -> Void = {}
  @State private var choice: PictureServerChoice?
  @State private var address = ""
  @State private var problem: String?
  /// No relay said whether the account has a list of its own.
  @State private var isListUnknown = false
  @FocusState private var isTyping: Bool

  var body: some View {
    Form {
      if case .list(let server) = choice {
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
          TextField("pictures.example.com", text: $address)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .submitLabel(.done)
            .focused($isTyping)
            .onSubmit(save)
            .accessibilityLabel("Server address")
            .accessibilityIdentifier("pictureServer.address")
          if let problem {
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
            if isListUnknown {
              Text(
                "Your relays did not say whether your account has a list of picture servers. If it has, the list counts."
              )
              .accessibilityIdentifier("pictureServer.listUnknown")
            }
          }
        }
      }
    }
    .navigationTitle("Picture server")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if !isListed {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", action: save)
            .disabled(!isChanged)
            .accessibilityIdentifier("pictureServer.save")
        }
      }
    }
    .onChange(of: address) { problem = nil }
    // Return put the keyboard away, and there is something to correct.
    .onChange(of: problem) { if problem != nil { isTyping = true } }
    .task {
      choice = await writer.pictureServer()
      if case .device(let server) = choice { address = server.name }
      if choice == nil { isTyping = true }
      do throws(WriteProblem) {
        // Also over what is being typed, which would not count.
        if case .list(let server) = try await writer.findPictureServer() { choice = .list(server) }
      } catch {
        isListUnknown = !Task.isCancelled
      }
    }
  }

  private static let explanation = String(
    localized: """
      Whoever runs the server sees every picture you post, your account and your IP address, and decides how long a \
      picture stays.
      """)

  private var isListed: Bool { if case .list = choice { true } else { false } }

  private var isChanged: Bool {
    let typed = address.trimmingCharacters(in: .whitespaces)
    return !typed.isEmpty && typed != choice?.server.name
  }

  private func save() {
    guard isChanged else { return }
    guard let server = PictureServer(address) else {
      problem = String(
        localized:
          "Not a server's address. It looks like pictures.example.com; IP addresses and local names are refused."
      )
      return
    }
    do { try writer.savePictureServer(server) } catch {
      problem = String(localized: "The address could not be saved.")
      return
    }
    choice = .device(server)
    address = server.name
    isTyping = false
    saved()
  }
}
