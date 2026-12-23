import SwiftUI

extension View {
  /// Hands the account's writer to everything in this view, and shows what it has to say or to ask. Once for the whole
  /// account: the rows' cells come and go, and a question must not go with one.
  func accountWriter(_ writer: AccountWriter) -> some View { modifier(AccountWriterModifier(writer: writer)) }
}

private struct AccountWriterModifier: ViewModifier {
  @Bindable var writer: AccountWriter
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .environment(\.accountWriter, writer)
      // The key cannot be read while the device is locked, and the app may have been launched then.
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { writer.refreshKey() }
      }
      .alert("Not possible", isPresented: isSet(\.problem), presenting: writer.problem) { _ in
      } message: { problem in
        Text(problem.message)
      }
      .alert("Delete this post?", isPresented: isSet(\.deleting), presenting: writer.deleting) { post in
        Button("Delete", role: .destructive) { Task { await writer.delete(post) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("It disappears here at once, and the relays that have it are asked to delete it. Some may keep it.")
      }
      .alert("Discard this post?", isPresented: isSet(\.discarding), presenting: writer.discarding) { post in
        Button("Discard", role: .destructive) { Task { await writer.discard(post) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("No relay took it. Its text will be lost.")
      }
      .sheet(item: $writer.sharing) { address in
        ShareSheet(text: address.text) { writer.sharing = nil }
          .presentationDetents([.medium, .large])
          .ignoresSafeArea()
      }
  }

  private func isSet<Value>(_ value: ReferenceWritableKeyPath<AccountWriter, Value?>) -> Binding<Bool> {
    Binding {
      writer[keyPath: value] != nil
    } set: { isSet in
      if !isSet { writer[keyPath: value] = nil }
    }
  }
}

/// The `nostr:` address the share sheet is open for.
struct SharedAddress: Identifiable, Hashable {
  let text: String
  var id: String { text }
}

/// The system's share sheet (decision 0007): `ShareLink` wants its text before the tap, and the address names a relay
/// only the sync knows.
private struct ShareSheet: UIViewControllerRepresentable {
  let text: String
  let ended: () -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, _, _, _ in ended() }
    return sheet
  }

  func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
