import AstrenzaDesign
import Compose
import NostrKit
import SwiftUI
import Sync
import SyncCore
import TimelineSources

/// The sync's status (`HomeStatus`) and relay diagnostics (`DiagnosticsSummary`) over the session's current state,
/// opened from Home and from the settings.
struct DiagnosticsView: View {
  let session: AccountSession
  /// The timeline shown in Home's place.
  let timeline: HomeTimelineModel
  /// Opens the page of those who have no relay.
  let open: (UnroutedPeople) -> Void
  @State private var messageProblems: [MessageProblem: Int] = [:]
  @State private var names: [PublicKey: String] = [:]
  private var readsOwnRelays: Bool { session.settings.mode == .ownRelays }

  var body: some View {
    let status = HomeStatus(session.state)
    let summary = DiagnosticsSummary(session.state)
    List {
      Section("Sync") {
        if let problem = session.syncProblem {
          ProblemLine(problem)
        }
        LabeledContent("Discovery", value: status.discovery)
          .accessibilityIdentifier("diagnostics.discovery")
        LabeledContent("Plan", value: status.plan ?? String(localized: "Not planned yet"))
        LabeledContent("Newest events", value: status.newestEvents.formatted())
          .accessibilityIdentifier("diagnostics.events")
        if let filled = status.filled {
          LabeledContent("Filled by itself", value: filled).accessibilityIdentifier("diagnostics.filled")
        }
        if let paused = status.paused { Text(paused).foregroundStyle(.warningText) }
      }
      Section("Plan") {
        Text(summary.coverage ?? String(localized: "No plan yet")).accessibilityIdentifier("diagnostics.coverage")
        ForEach(summary.relays) { row in
          VStack(alignment: .leading, spacing: 2) {
            Text(row.relay).font(.role(.relayAddress))
            Text("\(row.authors) authors · \(row.link) · \(row.events) events · \(row.failures) failures")
              .font(.role(.note))
              .foregroundStyle(.textSecondary)
          }
        }
      }
      if readsOwnRelays { unseen }
      Section("Authors without a usable route") {
        if summary.unrouted.isEmpty { EmptyLine(Text("None")) }
        UnroutedRows(groups: summary.unrouted, open: open)
      }
      if let shown = timeline.own {
        OwnPostsSection(subject: timeline.timeline?.subject, state: shown.state, open: open)
      }
      if !summary.refusing.isEmpty {
        Section("Relays that want fewer connections") { until(summary.refusing) }
          .accessibilityIdentifier("diagnostics.refusing")
      }
      Section("Degraded relays") {
        if summary.degraded.isEmpty { EmptyLine(Text("None")) }
        until(summary.degraded)
      }
      // Everybody is read from the account's own relays then, whatever route they have.
      if !readsOwnRelays {
        Section("Route sources") {
          ForEach(summary.routeSources) { LabeledContent($0.label, value: $0.count.formatted()) }
        }
      }
      Section("Resume results") {
        if summary.resumeResults.isEmpty { EmptyLine(Text("No results yet")) }
        ForEach(summary.resumeResults) { relay in
          VStack(alignment: .leading, spacing: 2) {
            Text(relay.relay).font(.role(.relayAddress))
            Text(relay.results.formatted(.list(type: .and, width: .narrow)))
              .font(.role(.note))
              .foregroundStyle(.textSecondary)
          }
        }
      }
      if !messageProblems.isEmpty {
        Section("Messages left out") {
          ForEach(MessageProblem.allCases, id: \.self) { problem in
            if let count = messageProblems[problem] { LabeledContent(problem.label, value: count.formatted()) }
          }
        }
      }
      if !summary.notes.isEmpty {
        Section("Notes") {
          ForEach(Array(summary.notes.enumerated()), id: \.offset) { Text($0.element).font(.role(.banner)) }
        }
      }
      #if DEBUG
        NavigationLink {
          DesignSamples()
        } label: {
          Text(verbatim: "Design samples")
        }
        .accessibilityIdentifier("diagnostics.design")
      #endif
    }
    .task { messageProblems = await session.messageProblems() }
    .task(id: session.state.discovery.account) { if readsOwnRelays { session.lookForUnseenFollows() } }
    .task(id: session.unseen.people) { names = await session.writer.names(of: Set(session.unseen.people ?? [])) }
    .navigationTitle("Relay diagnostics")
  }

  private func until(_ relays: [DiagnosticsSummary.Degraded]) -> some View {
    ForEach(relays) { relay in
      LabeledContent(relay.relay) {
        Text("until \(relay.until.formatted(date: .omitted, time: .shortened))")
      }
    }
  }

  /// Whom "My relays only" leaves out.
  private var unseen: some View {
    Section {
      if let people = session.unseen.people {
        if people.isEmpty { EmptyLine(Text("None")) }
        ForEach(people, id: \.self) { person in
          Text(verbatim: names[person] ?? HomeKeyLabel.short(person)).lineLimit(1)
            .accessibilityIdentifier("diagnostics.unseen")
        }
      } else if session.unseen.isAsking {
        Text("Asking your relays")
      } else {
        Text("Not known: a relay did not answer, or mobile data mode is on.")
      }
    } header: {
      Text("Followed, with nothing on your relays in the last 30 days")
    }
  }
}

/// How much of a timeline with posts of its own is read (docs/spec.md, "Timelines").
private struct OwnPostsSection: View {
  let subject: TimelineSubject?
  let state: SyncState
  let open: (UnroutedPeople) -> Void

  var body: some View {
    let summary = DiagnosticsSummary(state)
    switch subject {
    case .home, .list:
      Section {
        Text(summary.coverage ?? String(localized: "No plan yet")).accessibilityIdentifier("diagnostics.timeline")
        UnroutedRows(groups: summary.unrouted, open: open)
      } header: {
        Text(verbatim: TimelineOrigin(subject).title)
      }
    case .hashtags, .filter:
      Section {
        Text(summary.reach ?? String(localized: "No plan yet")).accessibilityIdentifier("diagnostics.timeline")
        ForEach(summary.leftOut) { relay in
          VStack(alignment: .leading, spacing: 2) {
            Text(relay.relay).font(.role(.relayAddress))
            Text(relay.reason).font(.role(.note)).foregroundStyle(.textSecondary)
          }
        }
      } header: {
        Text(verbatim: header)
      }
    case nil: EmptyView()
    }
  }

  private var header: String {
    if case .hashtags(let hashtags) = subject { return TimelinesModel.title(ofHashtags: hashtags) }
    return TimelineOrigin(subject).title
  }
}

extension MessageProblem {
  /// Nothing of who wrote or what: it is only counted.
  fileprivate var label: LocalizedStringKey {
    switch self {
    case .unreadable: "Could not be decrypted"
    case .wrongSender: "Sealed by somebody else than its writer"
    case .foreign: "Not between you and its people"
    case .unknownKind: "Files, reactions and other kinds"
    }
  }
}
