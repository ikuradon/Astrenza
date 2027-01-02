import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import Translation

/// What a tap or a swipe on a post asks or opens: whether to repost, delete or discard it or to unfollow somebody, why its
/// author stays muted, and the share sheet (`presentsWriting` shows them).
struct PostQuestions: ViewModifier {
  @Bindable var writer: AccountWriter
  /// The settings are open over it: they ask.
  let isCovered: Bool

  func body(content: Content) -> some View {
    content
      .alert(
        writer.reposting.map(writer.activity.isReposted) == true ? "You reposted this post" : "Repost this post?",
        isPresented: isSet(\.reposting), presenting: writer.reposting
      ) { post in
        if writer.activity.isReposted(post) {
          Button("Undo repost", role: .destructive) { Task { await writer.undoRepost(of: post) } }
          Button("Repost again") { Task { await writer.repost(post, again: true) } }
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
      .alert(
        writer.unfollowing.map { String(localized: "Unfollow @\($0.name)?") } ?? "", isPresented: isSet(\.unfollowing),
        presenting: writer.unfollowing
      ) { person in
        Button("Unfollow", role: .destructive) { Task { await writer.setFollowing(person.id, false) } }
        Button("Cancel", role: .cancel) {}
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

/// Why this app cannot unmute a person, and that a mute could not be saved.
private struct MuteQuestions: ViewModifier {
  let mutes: MuteModel
  let isCovered: Bool

  func body(content: Content) -> some View {
    content
      .alert(
        mutes.notice.map { String(localized: "@\($0.name) stays muted") } ?? "",
        isPresented: Binding(get: { !isCovered && mutes.notice != nil }, set: { if !$0 { mutes.notice = nil } }),
        presenting: mutes.notice
      ) { notice in
        Button("Pause the mute") { mutes.pause(MuteItem(kind: .person, value: notice.person.hex)) }
        Button("OK", role: .cancel) {}
      } message: { _ in
        Text(
          """
          Your Nostr mute list, which other apps write, mutes them. Astrenza never changes it: unmute them there, or \
          pause the mute on this device.
          """)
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
}

/// The `nostr:` address the share sheet is open for.
struct SharedAddress: Identifiable, Hashable {
  let text: String
  var id: String { text }
}

/// The system's share sheet (decision 0007): `ShareLink` wants its text before the tap, and the address names a relay
/// only the sync knows. A web address goes as one: some of the places to share to take no text.
private struct ShareSheet: UIViewControllerRepresentable {
  let text: String
  let ended: () -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let page = text.hasPrefix("http") ? URL(string: text) : nil
    let sheet = UIActivityViewController(activityItems: [page ?? text], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, _, _, _ in ended() }
    return sheet
  }

  func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
