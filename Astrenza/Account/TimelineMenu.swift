import HomeTimeline
import NostrKit
import SwiftUI
import SyncCore
import TimelineSources

/// Home's title: the name of the timeline shown, and the menu of Home and the user's own ones (docs/spec.md,
/// "Timelines").
struct TimelineMenu: View {
  let timelines: TimelinesModel

  var body: some View {
    Menu {
      Picker("Timeline", selection: Binding(get: { timelines.shown?.id }, set: { timelines.show($0) })) {
        Label("Home", systemImage: AccountTabsModel.Tab.home.symbol).tag(UserTimeline.ID?.none)
        ForEach(timelines.listed) { timeline in
          Label(timelines.title(of: timeline), systemImage: timeline.symbol).tag(UserTimeline.ID?.some(timeline.id))
        }
      }
      .pickerStyle(.inline)
      Button("Edit timelines", systemImage: "slider.horizontal.3") { timelines.isEditing = true }
        .accessibilityIdentifier("timelines.edit")
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: timelines.title)
          .font(.headline)
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.secondary)
      }
      .foregroundStyle(.primary)
      .contentShape(.rect)
      .accessibilityElement()
      .accessibilityLabel("Timeline")
      .accessibilityValue(Text(verbatim: timelines.title))
    }
    .accessibilityIdentifier("home.timeline")
  }
}

extension View {
  /// "Edit timelines". Presented from outside Home, which starts over with each list it shows: deleting the shown
  /// timeline would close the sheet.
  func editsTimelines(_ timelines: TimelinesModel) -> some View {
    sheet(isPresented: Binding(get: { timelines.isEditing }, set: { timelines.isEditing = $0 })) {
      TimelinesEditor(timelines: timelines)
    }
  }
}

/// The user's own timelines, to add, name, drag into order and delete.
private struct TimelinesEditor: View {
  @Bindable var timelines: TimelinesModel
  @State private var entry: TimelineEntry?
  @Environment(\.dismiss) private var dismiss

  private static let conditions: [(name: String, condition: HomeCondition)] = [
    ("media", .media), ("links", .links), ("reposts", .reposts),
  ]

  var body: some View {
    NavigationStack {
      List {
        if !timelines.listed.isEmpty {
          Section {
            ForEach(timelines.listed) { TimelineRow(timeline: $0, timelines: timelines) }
              .onMove { timelines.move(from: $0, to: $1) }
              .onDelete { timelines.delete(at: $0) }
          }
        }
        Section {
          ForEach(Self.conditions, id: \.name) { name, condition in
            TimelineSortRow(condition.title, detail: condition.detail, symbol: condition.symbol) {
              timelines.add(.home(condition))
            }
            .accessibilityIdentifier("timelines.add.\(name)")
          }
          row(of: .words)
        } header: {
          Text("Add")
        } footer: {
          Text("Each shows some of the posts of Home and keeps its own place. They stay on this device.")
        }
        Section {
          row(of: .hashtag)
          row(of: .person)
        } footer: {
          Text(
            """
            These have posts of their own, which load while they are shown. Of somebody who follows more than \
            \(TimelineSubject.followLimit) people, the \(TimelineSubject.followLimit) they followed last are read.
            """)
        }
      }
      // The handles show at once: this is what the screen is for.
      .environment(\.editMode, .constant(.active))
      .navigationTitle("Timelines")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $entry) { TimelineEntryView(entry: $0, timelines: timelines) }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("timelines.done")
        }
      }
      .saysTimelinesWereNotSaved($timelines.couldNotSave)
    }
  }

  private func row(of entry: TimelineEntry) -> some View {
    TimelineSortRow(entry.title, detail: entry.detail, symbol: entry.symbol) { self.entry = entry }
      .accessibilityIdentifier("timelines.add.\(entry.rawValue)")
  }
}

extension View {
  fileprivate func saysTimelinesWereNotSaved(_ isShown: Binding<Bool>) -> some View {
    alert("The timelines were not changed", isPresented: isShown) {
      Button("OK", role: .cancel) {}
    } message: {
      Text("This device's storage could not be written.")
    }
  }

  /// Over all tabs: a timeline was added from a profile or a hashtag's list, or could not be. `show`: shows it.
  func announcesTimelines(_ timelines: TimelinesModel, show: @escaping (UserTimeline) -> Void) -> some View {
    saysTimelinesWereNotSaved(
      Binding(get: { timelines.couldNotSave && !timelines.isEditing }, set: { timelines.couldNotSave = $0 })
    )
    .alert(
      "Added to timelines",
      isPresented: Binding(get: { timelines.announced != nil }, set: { if !$0 { timelines.announced = nil } }),
      presenting: timelines.announced
    ) { timeline in
      Button("Show it") { show(timeline) }
      Button("OK", role: .cancel) {}
    } message: { timeline in
      Text("“\(timelines.title(of: timeline))” is in the menu of Home’s title.")
    }
  }
}

/// A sort of timeline to add.
struct TimelineSortRow: View {
  private let title: String
  private let detail: String
  private let symbol: String
  private let action: () -> Void
  @ScaledMetric private var iconWidth: CGFloat = 26

  init(
    _ title: String, detail: String, symbol: String, action: @escaping () -> Void
  ) {
    (self.title, self.detail, self.symbol, self.action) = (title, detail, symbol, action)
  }

  var body: some View {
    Button(action: action) {
      // Not a `Label`, as in `TimelineRow`.
      HStack(spacing: 16) {
        Image(systemName: symbol)
          .frame(width: iconWidth)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title)
          Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
  }
}

/// One timeline: its name to write over, and what it shows. Without a name of its own it goes by that.
private struct TimelineRow: View {
  let timeline: UserTimeline
  let timelines: TimelinesModel
  @State private var name = ""
  @FocusState private var isNaming: Bool

  var body: some View {
    // Not a `Label`: at the largest text sizes it wraps its title under the icon, which pushes the field's text aside.
    HStack(spacing: 16) {
      Image(systemName: timeline.symbol)
        .foregroundStyle(.tint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        ZStack(alignment: .topLeading) {
          // Not the field's own prompt, which shrinks to one line: at large text sizes nobody could read it.
          if name.isEmpty {
            Button {
              isNaming = true
            } label: {
              Text(verbatim: timelines.kindTitle(of: timeline)).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.placeholder)
            .accessibilityHidden(true)
          }
          TextField(text: $name) { EmptyView() }
            .focused($isNaming)
            .submitLabel(.done)
            .accessibilityLabel("Name of the timeline \(timelines.kindTitle(of: timeline))")
            .accessibilityIdentifier("timelines.name")
        }
        // What a name of its own hides.
        if !timeline.name.isEmpty {
          Text(verbatim: timelines.detail(of: timeline)).font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
    .onAppear { name = timeline.name }
    .onChange(of: isNaming) { if !isNaming { save() } }
    // "Done" with the keyboard still up.
    .onDisappear(perform: save)
  }

  private func save() { timelines.rename(timeline.id, to: name) }
}

extension TimelinesModel {
  /// The name of the timeline shown.
  var title: String { shown.map(title(of:)) ?? String(localized: "Home") }

  func title(of timeline: UserTimeline) -> String { timeline.name.isEmpty ? kindTitle(of: timeline) : timeline.name }

  fileprivate func kindTitle(of timeline: UserTimeline) -> String {
    switch timeline.sort {
    case .home(let condition): condition.title
    case .own(.home(let person)): String(localized: "\(name(of: person))’s Home")
    case .own(.hashtag(let hashtag)): NotSentSection.line("#\(hashtag)")
    case nil: ""
    }
  }

  fileprivate func detail(of timeline: UserTimeline) -> String {
    switch timeline.sort {
    case .home(let condition): condition.detail
    case .own(.home(let person)): String(localized: "Posts of the people \(name(of: person)) follows")
    case .own(.hashtag(let hashtag)): String(localized: "Everybody’s posts with \(NotSentSection.line("#\(hashtag)"))")
    case nil: ""
    }
  }

  private func name(of person: PublicKey) -> String { names[person] ?? HomeKeyLabel.short(person) }
}

extension UserTimeline {
  fileprivate var symbol: String {
    switch sort {
    case .home(let condition): condition.symbol
    case .own(.home): TimelineEntry.person.symbol
    case .own(.hashtag): TimelineEntry.hashtag.symbol
    case nil: ""
    }
  }
}

extension HomeCondition {
  fileprivate var title: String {
    switch self {
    case .media: String(localized: "Media")
    case .links: String(localized: "Links")
    case .reposts: String(localized: "Reposts")
    case .words(let words): words.text
    }
  }

  fileprivate var detail: String {
    switch self {
    case .media: String(localized: "Posts with a picture or a video")
    case .links: String(localized: "Posts with a link to a web page")
    case .reposts: String(localized: "What people reposted")
    case .words(let words): String(localized: "Posts with “\(words.text)”")
    }
  }

  fileprivate var symbol: String {
    switch self {
    case .media: "photo"
    case .links: "link"
    case .reposts: "arrow.2.squarepath"
    case .words: TimelineEntry.words.symbol
    }
  }
}
