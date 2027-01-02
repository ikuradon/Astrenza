import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import SyncCore
import TimelineSources

/// The Search tab (docs/spec.md, "Search and hashtags"): the field, and under it what its text opens or finds. A SwiftUI
/// list, not the timeline's container: what it lists only grows at its ends, and nothing is restored. Not a lazy stack
/// either, which can lay out one tall post among short rows without end (docs/pitfalls.md).
///
/// Pushed over a profile or a timeline it searches that list alone (`SearchModel.list`), with the same rows.
struct SearchView: View {
  @Bindable var model: SearchModel
  let timelines: TimelinesModel
  var taps: TabTaps?
  /// The search a timeline is being made of.
  @State private var kept: KeptSearch?
  @Environment(\.timelineOpenAuthor) private var openAuthor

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
        .refreshesOnPull(telling: model.pulls.relays, taps: taps) { await model.pull() }
        .saysWhatPullsBrought(model.pulls)
        .takesBarAway()
        .onScrollPhaseChange { _, phase in source.moving(in: phase) }
        .onChange(of: model.term) {
          taps?.left = nil
          scroll.scrollTo(Self.top, anchor: .top)
        }
      }
    }
    .onAppear { model.appeared() }
    .onDisappear { model.disappeared() }
    .listedPostActions(source)
    .keepsSearch($kept, timelines: timelines)
    .navigationTitle(model.list.map { Text(verbatim: $0.title) } ?? Text("Search"))
    .navigationBarTitleDisplayMode(.inline)
  }

  private static let top = "top"

  @ViewBuilder private var results: some View {
    if let problem = model.problem { SearchNotice(problem, problem: .failed) }
    switch model.term {
    case .empty, .privateKey: hint
    case .person(let key):
      SearchOpenRow("Open this profile", detail: HomeKeyLabel.short(key), symbol: "person.crop.circle") {
        model.submit()
      }
    case .post(.id(let id), _):
      SearchOpenRow("Open this post", detail: HomeKeyLabel.short(id), symbol: "text.bubble") { model.submit() }
    case .post(.address(let article), _):
      SearchOpenRow("Open this article", detail: HomeKeyLabel.short(article.pubkey), symbol: "doc.text") {
        model.submit()
      }
    case .hashtag(let hashtag):
      SearchOpenRow("Posts with #\(NotSentSection.line(hashtag))", symbol: "number") { model.submit() }
    case .address(let address, _):
      self.address(address)
      people
    case .words:
      people
      storedPosts
      if model.isOnRelays {
        SearchRelaySection(model: model, timelines: timelines) { kept = KeptSearch($0, before: timelines.listed) }
        posts(source.found)
      }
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
        problem: .refused
      )
      .accessibilityIdentifier("search.keyRefused")
    } else {
      ContentUnavailableView {
        Label(
          model.list == nil ? "Search for people and posts" : "Search these posts", systemImage: "magnifyingglass")
      } description: {
        // Verbatim: read as Markdown, the example address is a link that opens Mail.
        Text(verbatim: explanation).foregroundStyle(.textSecondary)
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 40)
      .accessibilityIdentifier("search.hint")
    }
  }

  private var explanation: String {
    if let list = model.list {
      return list.scope.isOnRelays
        ? String(
          localized: """
            What you type is looked for on this device. Relays get it only when you tap "Search on relays" or the \
            keyboard's search key.
            """)
        : String(localized: "What you type is looked for on this device.")
    }
    return String(
      localized: """
        What you type is looked for on this device. Relays get it only when you tap "Search on relays" or the \
        keyboard's search key.

        #word shows a hashtag's posts, name@example.com or an npub a profile, and a note address a post.
        """)
  }

  // MARK: Parts

  @ViewBuilder private func address(_ address: NIP05Address) -> some View {
    SearchOpenRow(
      "Open \(NotSentSection.line("\(address)"))",
      detail: String(localized: "Asks \(NotSentSection.line(address.domain)) whose address it is"), symbol: "at",
      isRunning: model.lookup == .running
    ) { model.submit() }
    if case .failed(let why) = model.lookup {
      SearchNotice(why, problem: .failed).accessibilityIdentifier("search.lookupFailed")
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
      noneStored.hidden().overlay { LoadingPlanet(size: .small) }
    } else if model.hasMore {
      SearchMoreRow("Show more posts") { model.showMore() }.accessibilityIdentifier("search.more")
    } else if source.stored.isEmpty, model.problem == nil {
      noneStored.accessibilityIdentifier("search.noneStored")
    }
  }

  private var noneStored: some View {
    SearchNotice(
      model.list == nil
        ? String(localized: "No post on this device has these words.")
        : String(localized: "None of these posts on this device has these words."))
  }

  private func posts(_ ids: [EventID]) -> some View {
    ForEach(ids, id: \.self) { id in
      if let post = source.post(id) { ListedPost(post: post, source: source, identifier: "search.post") }
    }
  }
}

/// The field at the top of the screen. Its own, not the system's search bar: a private key ends the field it was typed
/// in, and that bar's cannot be replaced.
private struct SearchField: View {
  @Bindable var model: SearchModel
  @FocusState private var isFocused: Bool

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.textSecondary)
        .accessibilityHidden(true)
      TextField(
        "Search", text: $model.text,
        prompt: model.list == nil ? Text("People, posts or #hashtag") : Text("Words in these posts")
      )
      .focused($isFocused)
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
            .foregroundStyle(.textSecondary)
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(.rect)
        }
        .accessibilityIdentifier("search.clear")
      }
    }
    .padding(.horizontal, 14)
    .frame(minHeight: 44)
    .background(.surface, in: .rect(cornerRadius: Corner.bubble))
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    // Whoever opened the search of one list wants to type. Not again on the way back from a post it found.
    .onAppear { isFocused = model.list != nil && model.text.isEmpty }
  }
}
