import NostrKit
import RelayCore
import SwiftUI
import Sync
import SyncCore

/// The followed people no relay of the plan reads, for one reason. A page of them shows them as they were when it was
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

  /// The reason most people share first.
  static func groups(_ plan: PlanSummary) -> [UnroutedPeople] {
    plan.unrouted.map { reason, people in
      UnroutedPeople(
        reason: reason, people: people.map { Person(key: $0, relays: plan.unroutedRelays[$0] ?? []) })
    }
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
            .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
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
        author: person.key, profile: people.profiles[person.key], picturesReady: 0, size: size,
        pictures: people.pictures)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: people.name(of: person.key)).font(.headline).lineLimit(2)
        relays.font(.caption).foregroundStyle(.secondary)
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
