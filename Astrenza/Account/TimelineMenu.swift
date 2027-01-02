import AstrenzaDesign
import HomeTimeline
import SwiftUI
import TimelineSources

/// Home's title: the name of the timeline shown, and the menu of Home and the user's own ones (docs/spec.md,
/// "Timelines"), with the switch for Zen mode.
struct TimelineMenu: View {
  let tabs: AccountTabsModel
  /// What the list below shows of the timeline.
  var sort = HomeCondition.Sort.everything

  private var timelines: TimelinesModel { tabs.timelines }
  private var isZen: Binding<Bool> {
    Binding(get: { AppPreferences.shared.isZen }, set: { AppPreferences.shared.isZen = $0 })
  }
  private var title: String { ([timelines.title] + (sort == .everything ? [] : [sort.title])).joined(separator: " · ") }

  var body: some View {
    Menu {
      Picker("Timeline", selection: Binding(get: { timelines.shown?.id }, set: { timelines.show($0) })) {
        Label("Home", systemImage: AccountTabsModel.Tab.home.symbol).tag(UserTimeline.ID?.none)
        ForEach(timelines.listed) { timeline in
          Label(timelines.title(of: timeline), systemImage: timeline.symbol).tag(UserTimeline.ID?.some(timeline.id))
        }
      }
      .pickerStyle(.inline)
      if !tabs.home.narrowings.isEmpty, tabs.home.source != nil {
        Picker("Shows", selection: Binding(get: { sort }, set: { tabs.narrowHome(to: $0) })) {
          ForEach([.everything] + tabs.home.narrowings, id: \.self) { sort in
            Label(sort.narrowingTitle, systemImage: sort.symbol).tag(sort)
          }
        }
        .pickerStyle(.inline)
      }
      if tabs.home.source != nil {
        Button("Search these posts", systemImage: "magnifyingglass") { tabs.searchTimeline(named: title) }
          .accessibilityIdentifier("timelines.search")
      }
      Toggle("Zen mode", systemImage: "leaf", isOn: isZen).accessibilityIdentifier("timelines.zen")
      Button("Edit timelines", systemImage: "slider.horizontal.3") { timelines.isEditing = true }
        .accessibilityIdentifier("timelines.edit")
    } label: {
      HStack(spacing: 4) {
        // The bar gives a title all the room it wants, also what is behind the buttons beside it.
        UpToWidth(210) {
          Text(verbatim: title)
            .font(.role(.noticeTitle))
            .lineLimit(1)
        }
        Image(systemName: "chevron.down")
          .font(.role(.smallest).weight(.bold))
          .foregroundStyle(.textSecondary)
      }
      .foregroundStyle(Color.primary)
      .contentShape(.rect)
      .accessibilityElement()
      .accessibilityLabel("Timeline")
      .accessibilityValue(Text(verbatim: title))
    }
    .accessibilityIdentifier("home.timeline")
  }
}

/// As wide as what is in it, but never wider than this.
struct UpToWidth: Layout {
  private let limit: CGFloat

  init(_ limit: CGFloat) { self.limit = limit }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let width = min(proposal.width ?? limit, limit)
    return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

extension View {
  /// "Edit timelines". Presented from outside Home, which starts over with each list it shows: deleting the shown
  /// timeline would close the sheet.
  func editsTimelines(_ timelines: TimelinesModel, people: MessagePeople) -> some View {
    sheet(isPresented: Binding(get: { timelines.isEditing }, set: { timelines.isEditing = $0 })) {
      TimelinesEditor(timelines: timelines, people: people)
    }
  }
}

/// The sheet over Home.
private struct TimelinesEditor: View {
  let timelines: TimelinesModel
  let people: MessagePeople
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      TimelinesPage(timelines: timelines, people: people)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("timelines.done")
          }
        }
    }
  }
}

/// The user's own timelines, to add, name, drag into order and delete, and what each shows, and the account's lists:
/// from Home's menu and in the settings.
struct TimelinesPage: View {
  @Bindable var timelines: TimelinesModel
  /// The names and pictures of the people on the account's lists.
  let people: MessagePeople
  @State private var form: FormRoute?

  private enum FormRoute: Hashable {
    case new
    case change(UserTimeline)
    case lists
  }

  var body: some View {
    List {
      if !timelines.listed.isEmpty {
        Section {
          ForEach(timelines.listed) { timeline in
            TimelineRow(timeline: timeline, timelines: timelines) { form = .change(timeline) }
          }
          .onMove { timelines.move(from: $0, to: $1) }
          .onDelete { timelines.delete(at: $0) }
        }
      }
      Section {
        Button("Add a timeline", systemImage: "plus") { form = .new }
          .accessibilityIdentifier("timelines.add")
      } note: {
        Text(
          """
          A timeline shows some of the posts of Home, somebody else’s Home, hashtags, the people on a list, what \
          relays have, or what they find for your words, and keeps its own place. Timelines stay on this device.
          """)
      }
      if timelines.lists != nil {
        Section {
          Button("Your lists", systemImage: "person.2") { form = .lists }
            .accessibilityIdentifier("timelines.lists")
        } note: {
          Text("Lists of people, which every Nostr app can read.")
        }
      }
    }
    // The handles show at once: this is what the screen is for.
    .environment(\.editMode, .constant(.active))
    .navigationTitle("Timelines")
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(item: $form) { form in
      switch form {
      case .new: TimelineForm(timelines: timelines)
      case .change(let timeline): TimelineForm(timelines: timelines, changing: timeline)
      case .lists:
        if let lists = timelines.lists { PeopleListsView(model: lists, timelines: timelines, people: people) }
      }
    }
    .saysTimelinesWereNotSaved($timelines.couldNotSave)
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

  /// Over all tabs: a timeline was added from a profile or a hashtag's list, or could not be. `isCovered`: the settings
  /// are open, whose page says it itself. `show`: shows it.
  func announcesTimelines(
    _ timelines: TimelinesModel, isCovered: Bool, show: @escaping (UserTimeline) -> Void
  ) -> some View {
    saysTimelinesWereNotSaved(
      Binding(
        get: { timelines.couldNotSave && !timelines.isEditing && !isCovered }, set: { timelines.couldNotSave = $0 })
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

/// One timeline: its name to write over, and what it shows, to change. Without a name of its own it goes by that.
private struct TimelineRow: View {
  let timeline: UserTimeline
  let timelines: TimelinesModel
  let change: () -> Void
  @State private var name = ""
  @FocusState private var isNaming: Bool
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    // At the largest text sizes the name needs the width: it stands alone, over the button.
    let isLarge = textSize.isAccessibilitySize
    // Not a `Label`: at those sizes it wraps its title under the icon, which pushes the field's text aside.
    HStack(spacing: 16) {
      if !isLarge {
        Image(systemName: timeline.symbol)
          .foregroundStyle(.tint)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        KeylessField(text: $name, instead: timeline.name) { nameField }
        // What a name of its own hides.
        if !timeline.name.isEmpty {
          Text(verbatim: timelines.contentsTitle(of: timeline)).font(.role(.detail)).foregroundStyle(.textSecondary)
        }
        if isLarge { changeButton }
      }
      if !isLarge { changeButton }
    }
    .onAppear { name = timeline.name }
    .onChange(of: isNaming) { if !isNaming { save() } }
    // "Done" with the keyboard still up.
    .onDisappear(perform: save)
  }

  private var nameField: some View {
    ZStack(alignment: .topLeading) {
      // Not the field's own prompt, which shrinks to one line: at large text sizes nobody could read it.
      if name.isEmpty {
        Button {
          isNaming = true
        } label: {
          Text(verbatim: timelines.contentsTitle(of: timeline)).multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.placeholder)
        .accessibilityHidden(true)
      }
      TextField(text: $name) { EmptyView() }
        .focused($isNaming)
        .submitLabel(.done)
        .accessibilityLabel("Name of the timeline \(timelines.contentsTitle(of: timeline))")
        .accessibilityIdentifier("timelines.name")
    }
  }

  private var changeButton: some View {
    Button("Change what \(timelines.title(of: timeline)) shows", systemImage: "slider.horizontal.3", action: change)
      .labelStyle(.iconOnly)
      // Its own tap: the row's would press every button in it.
      .buttonStyle(.quiet)
      .accessibilityIdentifier("timelines.change")
  }

  private func save() { timelines.rename(timeline.id, to: name) }
}
