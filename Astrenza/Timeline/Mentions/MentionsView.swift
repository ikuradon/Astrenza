import HomeTimeline
import SwiftUI
import TimelineSources

/// The Mentions tab (docs/spec.md). The model lives and runs with the session, not with the screen, as the Profile
/// tab's does (`ProfileView`).
struct MentionsView: View {
  let model: MentionsTimelineModel
  /// A post or a profile opened from the list is on top of it.
  let isCovered: Bool
  var taps: TabTaps?
  @State private var wasCovered = false

  var body: some View {
    Group {
      if let source = model.source {
        CollectionTimelineList(source: source, taps: taps)
          .id(ObjectIdentifier(source))
          .overlay {
            if isEmpty(source) {
              ContentUnavailableView(
                model.choice.shown == .written ? "No replies or mentions yet" : "Nobody has mentioned you yet",
                systemImage: "at"
              )
              // A pull and the end row work through it.
              .allowsHitTesting(false)
              .accessibilityIdentifier("mentions.empty")
            }
          }
      } else {
        LatePlanet()
      }
    }
    .composesOverList(problem: model.problem, identifier: "mentions")
    .presentsReactions(of: model.people?.source, closed: model.peopleClosed)
    .navigationTitle("Mentions")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) { MentionsSwitch(model: model) }
      ToolbarItem(placement: .topBarTrailing) { MentionsMenu(model: model) }
    }
    .onAppear {
      model.appeared(back: wasCovered)
      wasCovered = false
    }
    .onDisappear { model.disappeared() }
    .onChange(of: isCovered) { _, isCovered in if isCovered { wasCovered = true } }
  }

  /// No entry, and no relay has an older one: until then the end row says what is going on.
  private func isEmpty(_ source: HomeTimelineSource) -> Bool {
    guard source.rows.count == 1, case .end(let end) = source.rows.first?.content else { return false }
    return end == .exhausted
  }
}

/// In the place of the title: everything, or only what others wrote.
private struct MentionsSwitch: View {
  let model: MentionsTimelineModel

  var body: some View {
    Picker(
      String(
        localized: "mentions.shows", defaultValue: "Shows",
        comment: "VoiceOver, Mentions: everything, or only replies and mentions"),
      selection: Binding(
        get: { model.choice.shown }, set: { model.choose(MentionsChoice(shown: $0, grouping: model.choice.grouping)) })
    ) {
      Text(
        String(
          localized: "mentions.all", defaultValue: "All", comment: "Mentions, a switch of two: everything, beside \"@\""
        )
      ).tag(MentionsShown.everything)
      Text(verbatim: "@").accessibilityLabel("Replies and mentions").tag(MentionsShown.written)
    }
    .pickerStyle(.segmented)
    .frame(width: 168)
    // Until the list is there.
    .disabled(model.source == nil)
    .accessibilityIdentifier("mentions.shown")
  }
}

/// How the reactions to one post and its reposts stand together.
private struct MentionsMenu: View {
  let model: MentionsTimelineModel

  var body: some View {
    Menu("More", systemImage: "ellipsis") {
      // Not a picker: its heading does not show in a menu, nor does that of a section around it.
      Section("Reactions and reposts") {
        ForEach(HomeActivityGrouping.allCases, id: \.self) { grouping in
          Toggle(
            isOn: Binding(
              get: { model.choice.grouping == grouping },
              set: { _ in model.choose(MentionsChoice(shown: model.choice.shown, grouping: grouping)) })
          ) { Text(grouping.title) }
        }
      }
    }
    .disabled(model.source == nil)
    .accessibilityIdentifier("mentions.menu")
  }
}

extension HomeActivityGrouping {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .each: "Each on its own"
    case .adjacent: "Next to each other"
    case .byPost: "By post"
    }
  }
}
