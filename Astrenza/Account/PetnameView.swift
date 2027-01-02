import AstrenzaDesign
import HomeTimeline
import NostrKit
import StoreCore
import SwiftUI
import TimelineSources

/// Whom a name is for, as their profile shows them.
struct NamedPerson: Identifiable {
  let id: PublicKey
  let profile: HomeProfile?
}

/// The sheet of "Give a name" in a person's menu (docs/spec.md, "Profile"): the account's own name for them, which
/// stays on this iPhone.
struct PetnameView: View {
  let person: NamedPerson
  let writer: AccountWriter
  @State private var text: String
  /// What the field began with.
  @State private var start: String
  /// That is the name another app wrote into the follow list.
  @State private var isOffered = false
  @State private var isRefused = false
  @FocusState private var isWriting: Bool
  @Environment(\.dismiss) private var dismiss

  init(person: NamedPerson, writer: AccountWriter) {
    (self.person, self.writer) = (person, writer)
    let name = writer.petnames.names[person.id] ?? ""
    (_text, _start) = (State(initialValue: name), State(initialValue: name))
  }

  private var given: String? { writer.petnames.names[person.id] }
  private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Name", text: $text)
            .focused($isWriting)
            .submitLabel(.done)
            .onSubmit { if canSave { save(text) } }
            .accessibilityIdentifier("petname.field")
        } header: {
          PublicNameLine(person: person.id, profile: person.profile).textCase(nil)
        } note: {
          VStack(alignment: .leading, spacing: 8) {
            if isOffered, text == start { Text("From your follow list, which everybody can read.") }
            if isRefused { ProblemLine(Text("The name could not be saved. Try again."), letters: .detail) }
            Text(
              """
              Only you see this name, in place of the one they chose. It stays on this device, is in no backup, and is \
              gone once the account is removed.
              """)
          }
        }
        if given != nil {
          Section {
            Button("Remove the name", role: .destructive) { save("") }
              .accessibilityIdentifier("petname.remove")
          }
        }
      }
      .navigationTitle(
        String(
          localized: "petname.title", defaultValue: "Give a name",
          comment: "Title of the sheet to give somebody a name of one's own, or to change it: between two buttons")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          MainBarButton("Save") { save(text) }
            .disabled(!canSave)
            .accessibilityIdentifier("petname.save")
        }
      }
    }
    .presentationDetents([.medium, .large])
    .holdsWriting(text != start)
    .interactiveDismissDisabled(text != start)
    .onAppear { isWriting = true }
    .task { await begin() }
  }

  /// Nothing typed takes a name away that is there.
  private var canSave: Bool { typed != (given ?? "") }

  private func save(_ name: String) {
    isRefused = !writer.petnames.give(name, to: person.id)
    if !isRefused { dismiss() }
  }

  /// Nothing is taken over by itself: the name of the follow list stands in the empty field, to be saved or not.
  private func begin() async {
    // Once more, when they could not be read before.
    await writer.petnames.load()
    guard text.isEmpty else { return }
    if let given {
      (text, start) = (given, given)
      return
    }
    let lists = Filter(authors: [writer.account], kinds: [3], limit: 1)
    let list = await writer.read { try $0.events(matching: lists).first }
    guard let name = Petnames.offered(for: person.id, in: list), text.isEmpty else { return }
    (text, start, isOffered) = (name, name, true)
  }
}

/// What somebody calls themselves, where the user's name for them stands beside it.
struct PublicNameLine: View {
  let person: PublicKey
  let profile: HomeProfile?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if let profile, let name = profile.publicName {
      NameAndHandle(
        name: HomeRichText.text(
          HomeEmojiText.runs(name, emoji: profile.publicEmoji), style: .subheadline, size: dynamicTypeSize
        ) { ResolverDisplay.shared.image($0, .emoji) }.font(.role(.rowText)),
        handle: profile.publicHandle, handleFont: .subheadline)
    } else {
      Text("No public name").font(.role(.rowText)).lineLimit(1)
    }
  }
}
