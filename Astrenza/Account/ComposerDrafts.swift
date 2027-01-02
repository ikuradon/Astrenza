import AstrenzaDesign
import Compose
import HomeTimeline
import NostrKit
import Observation
import Store
import SwiftUI
import TimelineSources

/// The account's other drafts, for the composer that is open (docs/spec.md, "Drafts").
@MainActor @Observable
final class ComposerDraftList {
  struct Entry: Identifiable, Equatable {
    let place: DraftPlace
    /// How the first post that has a text begins.
    let text: String
    /// Whose post is answered or quoted, when it is on this device.
    let person: String?
    let posts: Int
    /// The posts before these are out.
    let isRest: Bool
    let pictures: Int
    let savedAt: Int64?
    var id: DraftPlace { place }
  }

  private(set) var entries: [Entry] = []
  @ObservationIgnored private let writer: AccountWriter
  /// The draft that is open; nil: none is, and the list has all of them.
  @ObservationIgnored let place: DraftPlace?

  init(writer: AccountWriter, besides place: DraftPlace? = nil) { (self.writer, self.place) = (writer, place) }

  func read() async {
    let texts = await writer.drafts.all()
    let files = try? writer.pictures().files
    let known = Set(texts.map(\.place))
    let (pictures, all) = await Task.detached {
      let places = files?.places() ?? []
      // Pictures alone have no text in the store.
      let alone = places.filter { !known.contains($0) }
        .map { KeptDraft(place: $0, draft: "", savedAt: files?.savedAt($0)) }
      let all = (texts + alone).map { kept in
        // A picture that is changed saves no text. What the store did not take has no time, and was written last.
        let savedAt = kept.savedAt.map { max($0, files?.savedAt(kept.place) ?? 0) }
        return KeptDraft(place: kept.place, draft: kept.draft, savedAt: savedAt)
      }
      return (
        Dictionary(uniqueKeysWithValues: places.map { ($0, files?.pictures(at: $0).count ?? 0) }),
        all.sorted { ($0.savedAt ?? .max) > ($1.savedAt ?? .max) }
      )
    }.value
    var entries: [Entry] = []
    for kept in all where kept.place != place {
      let posts = kept.draft.posts
      let isRest =
        switch kept.draft.after {
        case nil: false
        // What another account posted is not in the store of this one.
        case .some where kept.draft.account != nil: true
        case let after?: await !writer.isGone(after)
        }
      entries.append(
        Entry(
          place: kept.place, text: posts.first { !$0.isBlank }?.text ?? "", person: await person(of: kept.place),
          posts: posts.count, isRest: isRest, pictures: pictures[kept.place] ?? 0,
          savedAt: kept.savedAt))
    }
    self.entries = entries
  }

  private func person(of place: DraftPlace) async -> String? {
    let petnames = writer.petnames.names
    guard let id = place.post,
      let post = await writer.read({ try ComposerModel.post(id, in: $0, petnames: petnames) })
    else { return nil }
    return post.profile?.name ?? HomeKeyLabel.short(post.author)
  }

  func remove(_ entry: Entry) {
    writer.removeDraft(at: entry.place)
    entries.removeAll { $0.id == entry.id }
  }
}

extension DraftPlace {
  /// The post that is answered or quoted.
  var post: EventID? {
    switch self {
    case .newPost, .another: nil
    case .reply(let post), .quote(let post): post
    }
  }

  var isNewPost: Bool { post == nil }
}

/// The list of them: a tap goes on with one, a swipe deletes one.
struct ComposerDraftsView: View {
  let list: ComposerDraftList
  let open: (DraftPlace) -> Void
  @State private var deleting: ComposerDraftList.Entry?
  @State private var editMode = EditMode.inactive
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        ForEach(list.entries) { entry in
          Button {
            open(entry.place)
          } label: {
            ComposerDraftRow(entry: entry)
          }
          .foregroundStyle(Color.primary)
          .accessibilityIdentifier("drafts.draft")
        }
        .onDelete { deleting = $0.first.map { list.entries[$0] } }
      }
      .listStyle(.plain)
      .overlay {
        if list.entries.isEmpty {
          ContentUnavailableView(
            list.place == nil ? "No drafts yet" : "No other drafts", systemImage: "square.and.pencil",
            description: Text("What you write and do not post is kept here.").foregroundStyle(.textSecondary))
        }
      }
      .navigationTitle("Drafts")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        SheetEditButtons(
          editMode: $editMode, identifier: "drafts", canEdit: !list.entries.isEmpty, close: { dismiss() })
      }
      .environment(\.editMode, $editMode)
      .onChange(of: list.entries.isEmpty) { _, isEmpty in if isEmpty { editMode = .inactive } }
      // An alert: a dialog of the list points at nothing, and one of a row takes the list away with it when the swipe ends.
      .alert(
        "Delete this draft?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
      ) {
        Button("Delete draft", role: .destructive) {
          if let deleting { list.remove(deleting) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Its text and pictures are deleted from this device.")
      }
    }
    .task { await list.read() }
  }
}

private struct ComposerDraftRow: View {
  let entry: ComposerDraftList.Entry
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline) {
        kind.font(.role(.rowText)).foregroundStyle(.textSecondary).lineLimit(1)
        Spacer(minLength: 8)
        if let savedAt = entry.savedAt { HomeRowTime(createdAt: savedAt) }
      }
      if entry.text.isEmpty {
        (entry.pictures > 0 ? Text("A post without text") : Text("Nothing written yet")).foregroundStyle(.textSecondary)
      } else {
        Text(verbatim: entry.text).lineLimit(3)
      }
      if entry.posts > 1 || entry.pictures > 0 {
        layout {
          if entry.posts > 1 { Label("\(entry.posts) posts", systemImage: "square.stack") }
          if entry.pictures > 0 { Label("\(entry.pictures) pictures", systemImage: "photo") }
        }
        .font(.role(.detail))
        .labelIconToTitleSpacing(4)
        .foregroundStyle(.textSecondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
  }

  /// Below each other where they have no room side by side.
  private var layout: AnyLayout {
    dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
  }

  private var kind: Text {
    if entry.isRest { return Text("Rest of the thread") }
    switch entry.place {
    case .newPost, .another: return Text("New post")
    case .reply: return entry.person.map { Text("Reply to \($0)") } ?? Text("Reply")
    case .quote: return entry.person.map { Text("Quote of \($0)") } ?? Text("Quote")
    }
  }
}
