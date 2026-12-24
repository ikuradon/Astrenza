import NostrKit
import SwiftUI
import TimelineSources
import Translation

/// What a tap or a swipe on a post asks or opens: whether to repost, delete or discard it, for how long to mute its
/// author, and the share sheet (`presentsWriting` shows them).
struct PostQuestions: ViewModifier {
  @Bindable var writer: AccountWriter
  /// The settings are open over it: they ask.
  let isCovered: Bool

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
      .modifier(MuteQuestions(mutes: writer.mutes, isCovered: isCovered))
      .translationPresentation(isPresented: isSet(\.translating), text: writer.translating ?? "")
      .sheet(item: $writer.sharing, onDismiss: writer.sheetClosed) { address in
        ShareSheet(text: address.text) { writer.sharing = nil }
          .presentationDetents([.medium, .large])
          .ignoresSafeArea()
      }
  }

  private func isDeletion(_ id: EventID?) -> Bool { id.flatMap { writer.unsent[$0]?.kind } == 5 }

  private func isSet<Value>(_ value: ReferenceWritableKeyPath<AccountWriter, Value?>) -> Binding<Bool> {
    Binding {
      !isCovered && writer[keyPath: value] != nil
    } set: { isSet in
      if !isSet { writer[keyPath: value] = nil }
    }
  }
}

/// For how long to mute a person, why this app cannot unmute one, and that a mute could not be saved.
private struct MuteQuestions: ViewModifier {
  let mutes: MuteModel
  let isCovered: Bool

  func body(content: Content) -> some View {
    content
      .alert(
        mutes.question.map(title) ?? "",
        isPresented: Binding(get: { !isCovered && mutes.question != nil }, set: { if !$0 { mutes.question = nil } }),
        presenting: mutes.question
      ) { question in
        if question.isListed {
          Button("OK", role: .cancel) {}
        } else {
          ForEach(MuteLength.allCases, id: \.self) { length in
            Button(length.title) { _ = try? mutes.mute(.person, question.person.hex, for: length) }
          }
          Button("Cancel", role: .cancel) {}
        }
      } message: { question in
        question.isListed
          ? Text(
            "Your Nostr mute list, which other apps write, mutes them. Astrenza never changes it: unmute them there.")
          : Text("Their posts leave your lists at the next refresh. Only this device knows.")
      }
      .alert(
        "The mutes were not changed",
        isPresented: Binding(get: { !isCovered && mutes.couldNotSave }, set: { if !$0 { mutes.couldNotSave = false } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("They could not be saved on this device. Try again.")
      }
  }

  private func title(_ question: MuteQuestion) -> String {
    question.isListed
      ? String(localized: "@\(question.name) stays muted") : String(localized: "Mute @\(question.name)?")
  }
}

extension MuteLength {
  var title: String {
    switch self {
    case .day: String(localized: "For 1 day")
    case .week: String(localized: "For 1 week")
    case .forGood: String(localized: "For good")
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
