import AstrenzaDesign
import NostrKit
import RelayCore
import SwiftUI
import Sync
import SyncCore

/// The followed people who are read from no relay, for one reason. A page of them shows them as they were when it was
/// opened: the plan changes with every relay that fails, and a list must not move under the finger.
struct UnroutedPeople: Hashable, Identifiable {
  struct Person: Hashable {
    let key: PublicKey
    /// What their relay list names; none: nobody knows where they write.
    let relays: [RelayURL]
  }

  let reason: UnroutedReason
  let people: [Person]

  var id: UnroutedReason { reason }
  var label: String { DiagnosticsSummary.describe(reason) }

  /// The reason most people share first. `unanswered`: whom the plan reads from relays that are all tried in vain
  /// (`SyncState.unanswered`). For the user they are as unreachable as those the plan gave up already.
  static func groups(_ plan: PlanSummary, unanswered: [PublicKey: [RelayURL]] = [:]) -> [UnroutedPeople] {
    var groups = plan.unrouted.mapValues { $0.map { Person(key: $0, relays: plan.unroutedRelays[$0] ?? []) } }
    if !unanswered.isEmpty {
      let people = unanswered.map { Person(key: $0.key, relays: $0.value) }
      groups[.unreachable] = ((groups[.unreachable] ?? []) + people).sorted { $0.key < $1.key }
    }
    return groups.map { UnroutedPeople(reason: $0.key, people: $0.value) }
      .sorted { ($0.people.count, $1.label) > ($1.people.count, $0.label) }
  }
}

/// How many people have no relay, by reason, each a way to who they are.
struct UnroutedRows: View {
  let groups: [UnroutedPeople]
  let open: (UnroutedPeople) -> Void

  var body: some View {
    ForEach(groups) { group in
      Button {
        open(group)
      } label: {
        HStack {
          LabeledContent(group.label, value: group.people.count.formatted())
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.forward")
            .font(.role(.detailStrong)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
      }
      .tint(.primary)
      .accessibilityIdentifier("diagnostics.unrouted")
    }
  }
}

/// Who they are (docs/spec.md, "Relays and data"). A tap opens the profile.
struct UnroutedPeopleView: View {
  let group: UnroutedPeople
  let people: MessagePeople
  let open: (PublicKey) -> Void

  var body: some View {
    List {
      Section {
        ForEach(group.people, id: \.key) { person in
          Button {
            open(person.key)
          } label: {
            UnroutedPersonRow(person: person, people: people)
          }
          .tint(.primary)
          .accessibilityIdentifier("unrouted.person")
        }
      } header: {
        Text(verbatim: group.label)
      }
    }
    .navigationTitle("Authors without a usable route")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct UnroutedPersonRow: View {
  let person: UnroutedPeople.Person
  let people: MessagePeople
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    HStack(spacing: 12) {
      HomeAvatarCircle(
        author: person.key, profile: people.shownProfile(of: person.key), picturesReady: 0, size: size,
        pictures: people.pictures)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: people.shownName(of: person.key)).font(.role(.personName)).lineLimit(2)
        relays.font(.role(.note)).foregroundStyle(.textSecondary)
      }
      Spacer(minLength: 0)
    }
    .contentShape(.rect)
    .task(id: person.key) { people.show([person.key]) }
    .accessibilityElement(children: .combine)
  }

  private var relays: Text {
    guard !person.relays.isEmpty else { return Text("No relay known") }
    return Text(verbatim: person.relays.map(\.shownHost).formatted(.list(type: .and, width: .narrow)))
  }
}
