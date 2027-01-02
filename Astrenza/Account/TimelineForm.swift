import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import Sync
import SyncCore
import TimelineSources

/// What a timeline shows (docs/spec.md, "Timelines"): whose posts, and what they must be like. It adds a timeline, and
/// changes one there is: its conditions, its hashtags, or its relays and filter. Whose Home or which list it shows
/// stays, since its place would mean nothing in another.
struct TimelineForm: View {
  let timelines: TimelinesModel
  /// The one to change; `nil`: a new one.
  let timeline: UserTimeline?
  @State private var origin: TimelineOrigin
  /// Whose Home a new timeline shows, or whom a filter names next.
  @State private var person = PersonEntry()
  @State private var hashtags: String
  @State private var list: TimelineSubject?
  @State private var filter: FilterDraft
  @State private var newRelay = ""
  /// Why the relay typed was not added.
  @State private var refusal: String?
  @State private var sort: HomeCondition.Sort
  @State private var words: String
  @State private var without: String
  @State private var languages: Set<String>
  /// Why the person cannot be the timeline's.
  @State private var problem: String?
  @State private var editMode = EditMode.inactive
  @Environment(\.dismiss) private var dismiss

  /// `origin`: what a new one shows at first; `search`: one kept from the Search tab.
  init(
    timelines: TimelinesModel, changing timeline: UserTimeline? = nil, from origin: TimelineOrigin = .home,
    keeping search: FilterDraft? = nil
  ) {
    (self.timelines, self.timeline) = (timelines, timeline)
    let condition = timeline?.condition ?? HomeCondition()
    _origin = State(initialValue: timeline.map { TimelineOrigin($0.subject) } ?? (search == nil ? origin : .filter))
    _sort = State(initialValue: condition.sort)
    _words = State(initialValue: condition.words?.text ?? "")
    _without = State(initialValue: condition.without?.text ?? "")
    _languages = State(initialValue: condition.languages)
    _hashtags = State(initialValue: timeline?.hashtags.map { "#\($0)" }.joined(separator: " ") ?? "")
    let filter: PostFilter? = if case .filter(let filter) = timeline?.subject { filter } else { nil }
    _filter = State(initialValue: search ?? FilterDraft(account: timelines.account, filter))
  }

  var body: some View {
    Form {
      sourceSection
      if origin == .filter {
        TimelineFilterFields(
          timelines: timelines, draft: $filter, person: person, newRelay: $newRelay, refusal: $refusal,
          editMode: $editMode)
      }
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
      } note: {
        Text("All of these words. Capital letters make no difference, and a word may be part of a longer one.")
      }
      Section {
        wordsField("without", String(localized: "Does not contain"), $without)
      } header: {
        Text("Does not contain")
      } note: {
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
      } note: {
        LanguageChoice.explanation
      }
    }
    .editsLists($editMode, isEmpty: origin != .filter || filter.relays.isEmpty && filter.fields.people.isEmpty)
    .navigationTitle(timeline.map { Text(verbatim: timelines.title(of: $0)) } ?? Text("New timeline"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        MainBarButton(timeline == nil ? "Add" : "Save", action: save)
          .disabled(!isComplete || person.isLooking)
          .accessibilityIdentifier("timelines.save")
      }
    }
    .holdsWriting(true)
    .onAppear(perform: timelines.readSearchList)
    // Not on the rows of the lists: they come and go with the question, which would end with them.
    .task(id: origin) { if origin == .list, timeline == nil { await timelines.lists?.open() } }
    // Also when the languages open over it.
    .onDisappear(perform: person.stop)
    .onChange(of: person.text) { problem = nil }
    // As text a filter takes nobody from the field: whoever is still asked for would save the form without that person.
    .onChange(of: filter.isText, person.stop)
    .onChange(of: origin) {
      person.clear()
      problem = nil
      if !sorts.contains(sort) { sort = .everything }
    }
  }

  private func wordsField(_ name: String, _ label: String, _ text: Binding<String>) -> some View {
    TimelineFormField(
      name: name, label: label, prompt: String(localized: "Words"), text: text,
      problem: Self.problem(withLengthOf: text.wrappedValue))
  }

  private static func problem(withLengthOf text: String) -> String? {
    SearchWords.isTooLong(text)
      ? String(localized: "This is too long. Up to \(SearchWords.maximumLength) characters can be used.") : nil
  }

  /// Nothing of an empty field.
  static func problem(withHashtags text: String) -> String? {
    if let problem = problem(withLengthOf: text) { return problem }
    return text.allSatisfy(\.isWhitespace) || HashtagEntry.hashtags(in: text) != nil
      ? nil : String(localized: "Not every word of this can be a hashtag.")
  }

  private var sourceSection: some View {
    Section {
      if let timeline {
        LabeledContent("Posts of", value: whose(timeline))
      } else {
        Picker("Posts of", selection: $origin) {
          ForEach(TimelineOrigin.allCases) { Text(verbatim: $0.title).tag($0) }
        }
        .accessibilityIdentifier("timelines.origin")
      }
      switch origin {
      case .home, .filter: EmptyView()
      case .hashtag:
        TimelineFormField(
          name: "hashtag", label: origin.title, prompt: String(localized: "#one #another"), text: $hashtags,
          problem: Self.problem(withHashtags: hashtags), isFocused: timeline == nil)
      case .person: if timeline == nil { personField }
      case .list:
        if timeline == nil {
          TimelineListChoice(model: timelines.lists, chosen: $list)
        } else if hidesPeople {
          Label(ListLines.hidesPeople, systemImage: "lock")
            .foregroundStyle(.textSecondary)
            .accessibilityElement(children: .combine)
        }
      }
    } note: {
      Text(verbatim: origin.explanation)
    }
  }

  @ViewBuilder private var personField: some View {
    HStack {
      TimelineFormField(
        name: "person", label: origin.title, prompt: String(localized: "npub or name@example.com"),
        text: $person.text, isFocused: true)
      if person.isLooking { ProgressView() }
    }
    if let problem = problem ?? person.problem {
      ProblemLine(problem, kind: .refused).accessibilityIdentifier("timelines.problem")
    }
  }

  /// What can be changed has fields of its own.
  private func whose(_ timeline: UserTimeline) -> String {
    switch timeline.subject {
    case .home?, .list?: timeline.subject.map(timelines.title(of:)) ?? ""
    default: origin.title
    }
  }

  /// The list of the timeline changed has people only its owner's apps can read.
  private var hidesPeople: Bool {
    guard case .list(let address, _)? = timeline?.subject else { return false }
    return timelines.shownLists[address]?.hasPrivatePart == true
  }

  /// A repost has no hashtags of its own.
  private var sorts: [HomeCondition.Sort] {
    HomeCondition.Sort.allCases.filter { origin != .hashtag || $0 != .reposts }
  }

  private var condition: HomeCondition {
    HomeCondition(sort, words: SearchWords(words), without: SearchWords(without), languages: languages)
  }

  /// What is asked for besides Home; nil: it is Home, or a person, whom only a tap may ask for.
  private var subject: TimelineSubject? {
    switch origin {
    case .home, .person: timeline?.subject
    case .hashtag: HashtagEntry.hashtags(in: hashtags).map(TimelineSubject.hashtags)
    case .list: timeline?.subject ?? list
    // A search that names no relay is kept with those it goes to now, which the form says.
    case .filter: filter.naming(timelines.searchRelays?.relays ?? []).filter.map(TimelineSubject.filter)
    }
  }

  /// There is something to show, and all that was typed counts. Whom a person's entry names is told only by a tap.
  private var isComplete: Bool {
    guard ![words, without, hashtags, filter.fields.hashtags].contains(where: SearchWords.isTooLong) else {
      return false
    }
    return switch origin {
    case .home: !condition.isEmpty
    case .person: timeline != nil || !person.isEmpty
    case .hashtag, .list: subject != nil
    // A relay or a person that was typed and not added yet is added by the tap.
    case .filter:
      filter.problem == nil
        && (subject != nil || !newRelay.allSatisfy(\.isWhitespace) || !filter.isText && !person.isEmpty)
    }
  }

  private func save() {
    // A key typed last may still be in its field.
    let typed = [person.text, words, without, hashtags, filter.fields.hashtags, filter.fields.search]
    guard isComplete, !person.isLooking, !typed.contains(where: SearchTerm.refusesToKeep),
      filter.text.map(FilterDraft.refusesToKeep) != true
    else { return }
    switch origin {
    case .home: save(.home(condition))
    case .person:
      if let subject { return save(.own(subject, condition)) }
      person.find(with: timelines) { add($0) }
    case .hashtag, .list: if let subject { save(.own(subject, condition)) }
    case .filter: saveFilter()
    }
  }

  private func save(_ contents: UserTimeline.Contents) {
    if let timeline { timelines.change(timeline.id, to: contents) } else { timelines.add(contents) }
    dismiss()
  }

  private func add(_ person: PublicKey) {
    guard person != timelines.account else {
      problem = String(localized: "That is this account. Its Home is Home.")
      return
    }
    save(.own(.home(of: person), condition))
  }

  /// With what was typed last: a relay or a person that cannot be added keeps the form open, and says why.
  private func saveFilter() {
    (refusal, newRelay) = filter.addRelay(newRelay)
    guard refusal == nil else { return }
    if !filter.isText, !person.isEmpty {
      return person.find(with: timelines) { found in
        if !filter.fields.people.contains(found) { filter.fields.people.append(found) }
        person.text = ""
        saveFilter()
      }
    }
    if let subject { save(.own(subject, condition)) }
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
              Text(verbatim: TimelineLanguages.name(of: language)).foregroundStyle(Color.primary)
              Spacer()
              Image(systemName: "checkmark").foregroundStyle(.tint).opacity(isChosen ? 1 : 0).accessibilityHidden(true)
            }
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isChosen ? .isSelected : [])
          .accessibilityIdentifier("timelines.language.\(language)")
        }
      } note: {
        Self.explanation
      }
    }
    .navigationTitle("Language")
    .navigationBarTitleDisplayMode(.inline)
    // The form it lies over.
    .holdsWriting(true)
  }
}
