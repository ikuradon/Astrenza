import HomeTimeline
import NostrKit
import SwiftUI
import Sync
import SyncCore
import TimelineSources

/// Whose posts a timeline shows.
enum TimelineOrigin: String, CaseIterable, Identifiable {
  case home
  case person
  case hashtag

  var id: Self { self }

  var title: String {
    switch self {
    case .home: String(localized: "Home")
    case .person: String(localized: "Someone’s Home")
    case .hashtag: String(localized: "A hashtag")
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .person: "person.crop.circle"
    case .hashtag: "number"
    }
  }

  fileprivate var prompt: String {
    self == .person ? String(localized: "npub or name@example.com") : String(localized: "#hashtag")
  }

  fileprivate var explanation: String {
    switch self {
    case .home:
      String(
        localized: """
          The posts of Home for which all of this holds. Choose at least one thing below: without any, it is Home.
          """)
    case .person:
      String(
        localized: """
          What this person sees in Home: the posts of the people they follow. Of somebody who follows more than \
          \(TimelineSubject.followLimit) people, the \(TimelineSubject.followLimit) they followed last are read.
          """)
    case .hashtag:
      String(localized: "Everybody’s posts with this hashtag on the relays you read from.")
    }
  }
}

/// What a timeline shows (docs/spec.md, "Timelines"): whose posts, and what they must be like. It adds a timeline, and
/// changes the conditions of one there is, whose source stays: its place would mean nothing in another.
struct TimelineForm: View {
  let timelines: TimelinesModel
  /// The one to change; `nil`: a new one.
  let timeline: UserTimeline?
  @State private var origin: TimelineOrigin
  /// Whom or what a new timeline is about.
  @State private var entry = ""
  @State private var sort: HomeCondition.Sort
  @State private var words: String
  @State private var without: String
  @State private var languages: Set<String>
  /// Why the entry names nobody.
  @State private var problem: String?
  /// Asks the domain of a NIP-05 address whom it names.
  @State private var lookup: Task<Void, Never>?
  @Environment(\.dismiss) private var dismiss

  private static let namesNobody = String(localized: "Enter an npub, or an address such as name@example.com.")

  init(timelines: TimelinesModel, changing timeline: UserTimeline? = nil) {
    (self.timelines, self.timeline) = (timelines, timeline)
    let condition = timeline?.condition ?? HomeCondition()
    _origin = State(initialValue: TimelineOrigin(timeline?.subject))
    _sort = State(initialValue: condition.sort)
    _words = State(initialValue: condition.words?.text ?? "")
    _without = State(initialValue: condition.without?.text ?? "")
    _languages = State(initialValue: condition.languages)
  }

  var body: some View {
    Form {
      sourceSection
      Section {
        Picker("Shows", selection: $sort) {
          ForEach(sorts, id: \.self) { Text(verbatim: $0.title).tag($0) }
        }
        .accessibilityIdentifier("timelines.shows")
      }
      Section {
        wordsField("words", String(localized: "Contains"), $words)
      } header: {
        Text("Contains")
      } footer: {
        Text("All of these words. Capital letters make no difference, and a word may be part of a longer one.")
      }
      Section {
        wordsField("without", String(localized: "Does not contain"), $without)
      } header: {
        Text("Does not contain")
      } footer: {
        Text(
          """
          None of these words. A word is found as a muted one is: “art” does not leave out “start”. In Japanese, \
          Chinese, Korean and Thai it is found anywhere.
          """)
      }
      Section {
        NavigationLink {
          LanguageChoice(chosen: $languages)
        } label: {
          LabeledContent(
            "Language", value: languages.isEmpty ? String(localized: "Any") : TimelineLanguages.title(of: languages))
        }
        .accessibilityIdentifier("timelines.language")
      } footer: {
        LanguageChoice.explanation
      }
    }
    .navigationTitle(timeline.map { Text(verbatim: timelines.title(of: $0)) } ?? Text("New timeline"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button(timeline == nil ? "Add" : "Save", action: save)
          .disabled(!isComplete || lookup != nil)
          .accessibilityIdentifier("timelines.save")
      }
    }
    // Also when the languages open over it.
    .onDisappear {
      lookup?.cancel()
      lookup = nil
    }
    .onChange(of: entry) { _, new in
      lookup?.cancel()
      (lookup, problem) = (nil, new.isEmpty ? problem : nil)
    }
    .onChange(of: origin) {
      (entry, problem) = ("", nil)
      if !sorts.contains(sort) { sort = .everything }
    }
  }

  private func wordsField(_ name: String, _ label: String, _ text: Binding<String>) -> some View {
    FormField(
      name: name, label: label, prompt: String(localized: "Words"), text: text,
      problem: SearchWords.isTooLong(text.wrappedValue)
        ? String(localized: "This is too long. Up to \(SearchWords.maximumLength) characters can be used.") : nil)
  }

  @ViewBuilder private var sourceSection: some View {
    Section {
      if let timeline {
        LabeledContent("Posts of", value: timeline.subject.map(timelines.title(of:)) ?? TimelineOrigin.home.title)
      } else {
        Picker("Posts of", selection: $origin) {
          ForEach(TimelineOrigin.allCases) { Text(verbatim: $0.title).tag($0) }
        }
        .accessibilityIdentifier("timelines.origin")
        if origin != .home {
          HStack {
            FormField(
              name: origin.rawValue, label: origin.title, prompt: origin.prompt, text: $entry, isFocused: true
            )
            .id(origin)
            if lookup != nil { ProgressView() }
          }
          if let problem {
            Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("timelines.problem")
          }
        }
      }
    } footer: {
      Text(verbatim: origin.explanation)
    }
  }

  /// A repost has no hashtags of its own.
  private var sorts: [HomeCondition.Sort] {
    HomeCondition.Sort.allCases.filter { origin != .hashtag || $0 != .reposts }
  }

  private var condition: HomeCondition {
    HomeCondition(sort, words: SearchWords(words), without: SearchWords(without), languages: languages)
  }

  /// The one hashtag typed, with its "#" or without.
  private var hashtag: String? {
    let word = entry.trimmingCharacters(in: .whitespacesAndNewlines)
    let isMarked = word.hasPrefix("#") || word.hasPrefix("＃")
    guard case .hashtag(let hashtag) = SearchTerm(isMarked ? word : "#\(word)") else { return nil }
    return hashtag
  }

  /// There is something to show, and all that was typed counts. Whom a person's entry names is told only by a tap.
  private var isComplete: Bool {
    guard !SearchWords.isTooLong(words), !SearchWords.isTooLong(without) else { return false }
    return switch origin {
    case .home: !condition.isEmpty
    case .person: timeline != nil || !entry.allSatisfy(\.isWhitespace)
    case .hashtag: timeline != nil || hashtag != nil
    }
  }

  private func save() {
    // A key typed last may still be in its field.
    guard isComplete, lookup == nil, ![entry, words, without].contains(where: SearchTerm.refusesToKeep) else { return }
    if let timeline {
      timelines.change(timeline.id, to: condition)
      return dismiss()
    }
    switch origin {
    case .home: add(.home(condition))
    case .person: addPerson()
    case .hashtag: if let hashtag { add(.own(.hashtag(hashtag), condition)) }
    }
  }

  private func add(_ contents: UserTimeline.Contents) {
    timelines.add(contents)
    dismiss()
  }

  private func addPerson() {
    switch SearchTerm(entry) {
    case .person(let person): add(person)
    case .address(let address, _):
      problem = nil
      lookup = Task {
        do throws(AccountEntry.Failure) {
          let person = try await timelines.lookUp("\(address)")
          if !Task.isCancelled { add(person) }
        } catch {
          guard !Task.isCancelled else { return }
          problem = if case .lookup = error { EntryProblem(error).message } else { Self.namesNobody }
        }
        // A cancelled one is forgotten already, and there may be another by now.
        if !Task.isCancelled { lookup = nil }
      }
    default: problem = Self.namesNobody
    }
  }

  private func add(_ person: PublicKey) {
    guard person != timelines.account else {
      problem = String(localized: "That is this account. Its Home is Home.")
      return
    }
    add(.own(.home(of: person), condition))
  }
}

extension TimelineOrigin {
  fileprivate init(_ subject: TimelineSubject?) {
    switch subject {
    case nil: self = .home
    case .home: self = .person
    case .hashtag: self = .hashtag
    }
  }
}

/// A line of text of the form.
private struct FormField: View {
  /// Its identifier, after "timelines.".
  let name: String
  let label: String
  let prompt: String
  @Binding var text: String
  /// Why the text cannot be used as it is.
  var problem: String?
  /// The keyboard comes with it.
  var isFocused = false
  @FocusState private var isTyping: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // Above the field: below it the keyboard is.
      if let problem {
        Text(verbatim: problem)
          .font(.footnote)
          .foregroundStyle(.red)
          .accessibilityIdentifier("timelines.\(name).problem")
      }
      KeylessField(text: $text) {
        TextField(prompt, text: $text)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.done)
          .focused($isTyping)
          .accessibilityLabel(Text(verbatim: label))
          .accessibilityIdentifier("timelines.\(name)")
      }
    }
    .onAppear { if isFocused { isTyping = true } }
  }
}

/// The languages to choose from, any number of them.
private struct LanguageChoice: View {
  @Binding private var chosen: Set<String>
  /// As they stood when the screen opened: a tap moves none.
  @State private var offered: [String]

  static var explanation: Text {
    Text(
      """
      Shows posts in any of the languages chosen. A post whose language is not clear, such as a very short one or a \
      picture without words, is shown too.
      """)
  }

  init(chosen: Binding<Set<String>>) {
    _chosen = chosen
    _offered = State(initialValue: TimelineLanguages.offered(chosen: chosen.wrappedValue))
  }

  var body: some View {
    List {
      Section {
        ForEach(offered, id: \.self) { language in
          let isChosen = chosen.contains(language)
          Button {
            if isChosen { chosen.remove(language) } else { chosen.insert(language) }
          } label: {
            HStack {
              Text(verbatim: TimelineLanguages.name(of: language)).foregroundStyle(.primary)
              Spacer()
              Image(systemName: "checkmark").foregroundStyle(.tint).opacity(isChosen ? 1 : 0).accessibilityHidden(true)
            }
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isChosen ? .isSelected : [])
          .accessibilityIdentifier("timelines.language.\(language)")
        }
      } footer: {
        Self.explanation
      }
    }
    .navigationTitle("Language")
    .navigationBarTitleDisplayMode(.inline)
  }
}
