import AstrenzaDesign
import SwiftUI
import SyncCore
import TimelineSources

/// The words a timeline has relays search for (docs/spec.md, "Timelines").
struct TimelineSearchSection: View {
  let timelines: TimelinesModel
  @Binding var draft: FilterDraft

  var body: some View {
    Section {
      TimelineFormField(
        name: "filter.search", label: String(localized: "Words to search for"), prompt: String(localized: "Words"),
        text: $draft.fields.search)
      SearchDestinationNote(timelines: timelines, draft: draft)
    } header: {
      Text("Words to search for")
    } note: {
      Text("The relay gets them as you type them, and decides what they mean.")
    }
  }
}

/// Who gets the words when the timeline names no relay, or that one is needed.
struct SearchDestinationNote: View {
  let timelines: TimelinesModel
  let draft: FilterDraft

  var body: some View {
    if draft.isSearch, draft.relays.isEmpty {
      Label {
        Text(verbatim: destination)
      } icon: {
        Image(systemName: "info.circle")
      }
      .font(.role(.detail))
      .foregroundStyle(.textSecondary)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("timelines.filter.destination")
    }
  }

  private var destination: String {
    if let relays = timelines.searchRelays, !draft.naming(relays.relays).relays.isEmpty {
      SearchRelaySection.destination(relays)
    } else {
      String(
        localized: """
          None of your relays is known to search. Add one that does under “Relays”: it gets these words, and no other \
          relay does.
          """)
    }
  }
}

/// A search kept from the Search tab, while the form of its timeline is open.
struct KeptSearch: Identifiable {
  let id = UUID()
  let draft: FilterDraft
  /// The timelines there were: one more is the one kept.
  private let before: Set<UserTimeline.ID>

  init(_ draft: FilterDraft, before listed: [UserTimeline]) {
    (self.draft, before) = (draft, Set(listed.map(\.id)))
  }

  func added(to listed: [UserTimeline]) -> UserTimeline? { listed.first { !before.contains($0.id) } }
}

extension View {
  /// The form over the search. Where the new timeline is, is said once the form is gone.
  func keepsSearch(_ kept: Binding<KeptSearch?>, timelines: TimelinesModel) -> some View {
    modifier(KeepsSearch(kept: kept, timelines: timelines))
  }
}

private struct KeepsSearch: ViewModifier {
  @Binding var kept: KeptSearch?
  let timelines: TimelinesModel
  /// The one whose form was open last: by the time it is gone, nothing is kept any more.
  @State private var last: KeptSearch?

  private func announce() { timelines.announced = last?.added(to: timelines.listed) }

  func body(content: Content) -> some View {
    content
      .onChange(of: kept?.id) { if let kept { last = kept } }
      .sheet(item: $kept, onDismiss: announce) { search in
        NavigationStack {
          TimelineForm(timelines: timelines, keeping: search.draft)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { kept = nil }.accessibilityIdentifier("timelines.cancel")
              }
            }
        }
      }
  }
}
