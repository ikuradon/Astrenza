import HomeTimeline
import SwiftUI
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
          Label(timeline.title, systemImage: timeline.symbol).tag(UserTimeline.ID?.some(timeline.id))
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
  @State private var entersWords = false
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
              timelines.add(condition)
            }
            .accessibilityIdentifier("timelines.add.\(name)")
          }
          TimelineSortRow(
            String(localized: "Words"), detail: String(localized: "Posts with the words you choose"),
            symbol: "text.magnifyingglass"
          ) { entersWords = true }
          .accessibilityIdentifier("timelines.add.words")
        } header: {
          Text("Add")
        } footer: {
          Text("Each shows some of the posts of Home and keeps its own place. They stay on this device.")
        }
      }
      // The handles show at once: this is what the screen is for.
      .environment(\.editMode, .constant(.active))
      .navigationTitle("Timelines")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(isPresented: $entersWords) { TimelineWordsView(timelines: timelines) }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("timelines.done")
        }
      }
      .alert("The timelines were not changed", isPresented: $timelines.couldNotSave) {
        Button("OK", role: .cancel) {}
      } message: {
        Text("This device's storage could not be written.")
      }
    }
  }
}

/// A sort of timeline to add.
struct TimelineSortRow: View {
  private let title: String
  private let detail: String
  private let symbol: String
  private let action: () -> Void

  init(
    _ title: String, detail: String, symbol: String, action: @escaping () -> Void
  ) {
    (self.title, self.detail, self.symbol, self.action) = (title, detail, symbol, action)
  }

  var body: some View {
    Button(action: action) {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title)
          Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
        }
      } icon: {
        Image(systemName: symbol)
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
        TextField(timeline.kindTitle, text: $name)
          .focused($isNaming)
          .submitLabel(.done)
          .accessibilityLabel("Name of the timeline \(timeline.kindTitle)")
          .accessibilityIdentifier("timelines.name")
        // What a name of its own hides.
        if !timeline.name.isEmpty {
          Text(verbatim: timeline.detail).font(.footnote).foregroundStyle(.secondary)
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
  var title: String { shown?.title ?? String(localized: "Home") }
}

extension UserTimeline {
  var title: String { name.isEmpty ? kindTitle : name }
  fileprivate var kindTitle: String { condition?.title ?? "" }
  fileprivate var detail: String { condition?.detail ?? "" }
  fileprivate var symbol: String { condition?.symbol ?? "" }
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
    case .words: "text.magnifyingglass"
    }
  }
}
