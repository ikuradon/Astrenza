import HomeTimeline
import NostrKit
import SwiftUI
import SyncCore
import TimelineSources

/// The Search tab (docs/spec.md, "Search and hashtags"): the field, and under it what its text opens or finds. A SwiftUI
/// list, not the timeline's container: what it lists only grows at its ends, and nothing is restored. Not a lazy stack
/// either, which can lay out one tall post among short rows without end (docs/pitfalls.md).
struct SearchView: View {
  @Bindable var model: SearchModel
  @Environment(\.timelineOpenAuthor) private var openAuthor
  @Environment(\.timelineOpenMedia) private var openMedia
  @Environment(\.timelineOpenNote) private var openNote
  @Environment(\.timelineOpenHashtag) private var openHashtag
  @Environment(\.accountWriter) private var writer

  private var source: SearchSource { model.source }

  var body: some View {
    VStack(spacing: 0) {
      SearchField(model: model)
      ScrollViewReader { scroll in
        List {
          Group {
            Color.clear.frame(height: 1).id(Self.top).accessibilityHidden(true)
            results
          }
          .listRowInsets(EdgeInsets())
          .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.immediately)
        .onScrollPhaseChange { _, phase in source.moving(phase != .idle) }
        .onChange(of: model.term) { scroll.scrollTo(Self.top, anchor: .top) }
      }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
    .environment(\.timelineRowActions, actions)
    .navigationTitle("Search")
    .navigationBarTitleDisplayMode(.inline)
  }

  private static let top = "top"

  private var actions: TimelineRowActions {
    TimelineRowActions(
      perform: { [source] in source.perform($0) }, openAuthor: { [openAuthor] in openAuthor.handler($0) },
      openMedia: { [openMedia] in openMedia.handler($0) }, openNote: { [openNote] in openNote.handler($0) },
      openHashtag: { [openHashtag] in openHashtag.handler($0) })
  }

  @ViewBuilder private var results: some View {
    if let problem = model.problem { SearchNotice(problem, symbol: "exclamationmark.triangle") }
    switch model.term {
    case .empty, .privateKey: hint
    case .person(let key):
      SearchOpenRow("Open this profile", detail: HomeKeyLabel.short(key), symbol: "person.crop.circle") {
        model.submit()
      }
    case .post(let id, _):
      SearchOpenRow("Open this post", detail: HomeKeyLabel.short(id), symbol: "text.bubble") { model.submit() }
    case .hashtag(let hashtag):
      SearchOpenRow("Posts with #\(NotSentSection.line(hashtag))", symbol: "number") { model.submit() }
    case .address(let address, _):
      self.address(address)
      people
    case .words:
      people
      storedPosts
      SearchRelaySection(model: model)
      posts(source.found)
    }
  }

  @ViewBuilder private var hint: some View {
    if model.keyRefused {
      SearchNotice(
        String(
          localized: """
            That was a private key. It was taken out of the field, and nothing was searched for. Never give it to \
            anyone.
            """),
        symbol: "key.slash"
      )
      .accessibilityIdentifier("search.keyRefused")
    } else {
      ContentUnavailableView {
        Label("Search for people and posts", systemImage: "magnifyingglass")
      } description: {
        // Verbatim: read as Markdown, the example address is a link that opens Mail.
        Text(
          verbatim: String(
            localized: """
              What you type is looked for on this device. Relays get it only when you ask them.

              #word shows a hashtag's posts, name@example.com or an npub a profile, and a note address a post.
              """))
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 40)
      .accessibilityIdentifier("search.hint")
    }
  }

  // MARK: Parts

  @ViewBuilder private func address(_ address: NIP05Address) -> some View {
    SearchOpenRow(
      "Open \(NotSentSection.line("\(address)"))",
      detail: String(localized: "Asks \(NotSentSection.line(address.domain)) whose address it is"), symbol: "at",
      isRunning: model.lookup == .running
    ) { model.submit() }
    if case .failed(let why) = model.lookup {
      SearchNotice(why, symbol: "exclamationmark.triangle").accessibilityIdentifier("search.lookupFailed")
    }
  }

  @ViewBuilder private var people: some View {
    if !source.people.isEmpty {
      SearchHeader("People")
      let shown = model.showsEveryone ? source.people[...] : source.people.prefix(Self.peopleShown)
      ForEach(shown) { person in
        SearchPersonRow(person: person, picturesReady: source.picturesReady) { openAuthor.handler(person.id) }
          .onAppear { source.appeared(person.id) }
          .onDisappear { source.disappeared(person.id) }
      }
      if shown.count < source.people.count {
        SearchMoreRow("Show all people") { model.showsEveryone = true }
          .accessibilityIdentifier("search.everyone")
      }
    }
  }

  private static let peopleShown = 5

  @ViewBuilder private var storedPosts: some View {
    SearchHeader("On this device")
    posts(source.stored)
    if model.isReading {
      // As high as the line that may take its place, so what is below stays where it is.
      noneStored.hidden().overlay { ProgressView() }
    } else if model.hasMore {
      SearchMoreRow("Show more posts") { model.showMore() }.accessibilityIdentifier("search.more")
    } else if source.stored.isEmpty, model.problem == nil {
      noneStored.accessibilityIdentifier("search.noneStored")
    }
  }

  private var noneStored: some View { SearchNotice(String(localized: "No post on this device has these words.")) }

  private func posts(_ ids: [EventID]) -> some View {
    ForEach(ids, id: \.self) { id in
      if let post = source.post(id) {
        VStack(spacing: 0) {
          HomePostRowContent(post: post)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, post.mute == .collapsed ? 12 : TimelineLayoutPolicy.postBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu { PostMenuButtons(post: post, writer: writer) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("search.post")
          Divider()
        }
        .onAppear { source.appeared(id) }
        .onDisappear { source.disappeared(id) }
      }
    }
  }
}

/// The field at the top of the screen. Its own, not the system's search bar: a private key ends the field it was typed
/// in, and that bar's cannot be replaced.
private struct SearchField: View {
  @Bindable var model: SearchModel

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField("Search", text: $model.text, prompt: Text("People, posts or #hashtag"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.search)
        .onSubmit { model.submit() }
        .accessibilityIdentifier("search.field")
        .id(model.keysTaken)
      if !model.text.isEmpty {
        Button {
          model.text = ""
        } label: {
          Label("Clear", systemImage: "xmark.circle.fill")
            .labelStyle(.iconOnly)
            .foregroundStyle(Color.secondary)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(.rect)
        }
        .accessibilityIdentifier("search.clear")
      }
    }
    .padding(.horizontal, 14)
    .frame(minHeight: 44)
    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }
}
