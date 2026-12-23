import NostrKit
import SwiftUI

/// What a tap or a swipe on a post asks or opens: whether to repost, delete or discard it, and the share sheet
/// (`presentsWriting` shows them).
struct PostQuestions: ViewModifier {
  @Bindable var writer: AccountWriter

  func body(content: Content) -> some View {
    content
      .alert(
        writer.reposting.map(writer.activity.isReposted) == true ? "Take the repost back?" : "Repost this post?",
        isPresented: isSet(\.reposting), presenting: writer.reposting
      ) { post in
        if writer.activity.isReposted(post) {
          Button("Undo repost", role: .destructive) { Task { await writer.undoRepost(of: post) } }
        } else {
          Button("Repost") { Task { await writer.repost(post) } }
        }
        Button("Quote") { writer.compose(at: .quote(of: post)) }
        Button("Cancel", role: .cancel) {}
      }
      .alert("Delete this post?", isPresented: isSet(\.deleting), presenting: writer.deleting) { post in
        Button("Delete", role: .destructive) { Task { await writer.delete(post) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("It disappears here at once, and the relays that have it are asked to delete it. Some may keep it.")
      }
      .alert(
        isDeletion(writer.discarding) ? "Discard this deletion?" : "Discard this post?",
        isPresented: isSet(\.discarding), presenting: writer.discarding
      ) { post in
        Button("Discard", role: .destructive) { Task { await writer.discard(post) } }
        Button("Cancel", role: .cancel) {}
      } message: { post in
        isDeletion(post)
          ? Text("No relay took it. What it deleted is shown again the next time the app opens.")
          : Text("No relay took it. Its text will be lost.")
      }
      .sheet(item: $writer.sharing, onDismiss: writer.sheetClosed) { address in
        ShareSheet(text: address.text) { writer.sharing = nil }
          .presentationDetents([.medium, .large])
          .ignoresSafeArea()
      }
  }

  private func isDeletion(_ id: EventID?) -> Bool { id.flatMap { writer.unsent[$0]?.kind } == 5 }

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
