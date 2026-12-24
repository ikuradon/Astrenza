import HomeTimeline
import NostrKit
import SwiftUI
import Sync
import SyncCore
import TimelineSources

/// The sorts of timelines "Edit timelines" has to ask something for.
enum TimelineEntry: String, Identifiable {
  case words
  case hashtag
  case person

  var id: Self { self }

  var title: String {
    switch self {
    case .words: String(localized: "Words")
    case .hashtag: String(localized: "Hashtag")
    case .person: String(localized: "Someone’s Home")
    }
  }

  var detail: String {
    switch self {
    case .words: String(localized: "Posts with the words you choose")
    case .hashtag: String(localized: "Everybody’s posts with a hashtag")
    case .person: String(localized: "Posts of the people somebody follows")
    }
  }

  var symbol: String {
    switch self {
    case .words: "text.magnifyingglass"
    case .hashtag: "number"
    case .person: "person.crop.circle"
    }
  }

  fileprivate var prompt: String {
    switch self {
    case .words: String(localized: "Words")
    case .hashtag: String(localized: "#hashtag")
    case .person: String(localized: "npub or name@example.com")
    }
  }

  fileprivate var explanation: String {
    switch self {
    case .words:
      String(
        localized: """
          Shows the posts of Home whose text has all of these words. Capital letters make no difference, and a word \
          may be part of a longer one.
          """)
    case .hashtag:
      String(
        localized: """
          Shows everybody’s posts with this hashtag on the relays you read from. You can also add it from the menu of \
          the hashtag’s list.
          """)
    case .person:
      String(
        localized: """
          Shows what this person sees in Home: the posts of the people they follow. You can also add it from the menu \
          of their profile.
          """)
    }
  }
}

/// "Edit timelines", "Add": what a new timeline shows (docs/spec.md, "Timelines").
struct TimelineEntryView: View {
  let entry: TimelineEntry
  let timelines: TimelinesModel
  @State private var text = ""
  /// Counts the keys taken out of the field: a new field forgets what the old one could undo to.
  @State private var keysTaken = 0
  @State private var problem: Problem?
  /// Asks the domain of a NIP-05 address whom it names.
  @State private var lookup: Task<Void, Never>?
  @FocusState private var isTyping: Bool
  @Environment(\.dismiss) private var dismiss

  private enum Problem: Equatable {
    case privateKey
    case other(String)
  }

  private static let namesNobody = Problem.other(
    String(localized: "Enter an npub, or an address such as name@example.com."))

  var body: some View {
    Form {
      Section {
        HStack {
          TextField(entry.prompt, text: $text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($isTyping)
            .onSubmit(add)
            .accessibilityIdentifier("timelines.\(entry.rawValue)")
            .id(keysTaken)
          if lookup != nil { ProgressView() }
        }
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          switch problem {
          case .privateKey:
            Text("That could be a private key. It was taken out of the field and not kept. Never give it to anyone.")
              .foregroundStyle(.red)
              .accessibilityIdentifier("timelines.keyRefused")
          case .other(let message):
            Text(verbatim: message).foregroundStyle(.red).accessibilityIdentifier("timelines.problem")
          case nil: EmptyView()
          }
          Text(verbatim: entry.explanation)
        }
      }
    }
    .navigationTitle(Text(verbatim: entry.title))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Add", action: add)
          .disabled(!isEntered || lookup != nil)
          .accessibilityIdentifier("timelines.\(entry.rawValue).add")
      }
    }
    .onAppear { isTyping = true }
    .onDisappear { lookup?.cancel() }
    .onChange(of: text) { entered() }
  }

  /// The one hashtag typed, with its "#" or without.
  private var hashtag: String? {
    let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let isMarked = word.hasPrefix("#") || word.hasPrefix("＃")
    guard case .hashtag(let hashtag) = SearchTerm(isMarked ? word : "#\(word)") else { return nil }
    return hashtag
  }

  /// There is something to add. Whom a person's entry names is told only by a tap.
  private var isEntered: Bool {
    switch entry {
    case .words: SearchWords(text) != nil
    case .hashtag: hashtag != nil
    case .person: !text.allSatisfy(\.isWhitespace)
    }
  }

  private func entered() {
    lookup?.cancel()
    lookup = nil
    guard SearchTerm.refusesToKeep(text) else {
      if !text.isEmpty { problem = nil }
      return
    }
    (text, problem, keysTaken) = ("", .privateKey, keysTaken + 1)
  }

  private func add() {
    guard isEntered, lookup == nil, !SearchTerm.refusesToKeep(text) else { return }
    switch entry {
    case .words: if let words = SearchWords(text) { finish(.home(.words(words))) }
    case .hashtag: if let hashtag { finish(.own(.hashtag(hashtag))) }
    case .person: addPerson()
    }
  }

  private func finish(_ sort: UserTimeline.Sort) {
    timelines.add(sort)
    dismiss()
  }

  private func addPerson() {
    switch SearchTerm(text) {
    case .person(let person): add(person)
    case .address(let address, _):
      problem = nil
      lookup = Task {
        do throws(AccountEntry.Failure) {
          let person = try await timelines.lookUp("\(address)")
          if !Task.isCancelled { add(person) }
        } catch {
          guard !Task.isCancelled else { return }
          problem = if case .lookup = error { .other(EntryProblem(error).message) } else { Self.namesNobody }
        }
        lookup = nil
      }
    default: problem = Self.namesNobody
    }
  }

  private func add(_ person: PublicKey) {
    guard person != timelines.account else {
      problem = .other(String(localized: "That is this account. Its Home is Home."))
      return
    }
    finish(.own(.home(of: person)))
  }
}
