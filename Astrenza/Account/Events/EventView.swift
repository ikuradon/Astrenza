import SwiftUI
import UIKit

/// "Show event", for who wants to see what a relay sent (docs/spec.md, "Show event"): a post's event, or the ones a
/// person's profile is made of. Nothing is asked for: it shows what this device has.
struct EventView: View {
  let request: EventRequest
  let writer: AccountWriter
  @State private var events: [ShownEvent]?
  /// The lists of a person that were tapped open.
  @State private var opened: Set<Int> = []

  var body: some View {
    EventSheet {
      if let events {
        if events.isEmpty { Text("This device does not have it.").foregroundStyle(.secondary) }
        ForEach(events) { event in
          if isOpen(event) {
            EventSections(event: event, title: title(of: event, among: events))
          } else {
            Button(event.kind == 3 ? "Show the follow list" : "Show the relay list") { opened.insert(event.kind) }
              .accessibilityIdentifier("event.show.\(event.kind)")
          }
        }
      }
    }
    .task { events = await writer.read { try request.events(in: $0) } ?? [] }
  }

  private func isOpen(_ event: ShownEvent) -> Bool {
    if case .person = request { event.kind == 0 || opened.contains(event.kind) } else { true }
  }

  private func title(of event: ShownEvent, among events: [ShownEvent]) -> LocalizedStringKey? {
    switch request {
    case .post: events.count == 1 ? nil : event.id == events[0].id ? "Repost" : "Post"
    case .person: event.kind == 0 ? "Profile" : event.kind == 3 ? "Follow list" : "Relay list"
    }
  }
}

/// The sheet around it.
struct EventSheet<Content: View>: View {
  @ViewBuilder let content: Content
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List { content }
        .navigationTitle("Event")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("event.done")
          }
        }
    }
  }
}

/// One event: what it is, its JSON, and the relays it came from.
struct EventSections: View {
  let event: ShownEvent
  var title: LocalizedStringKey?

  var body: some View {
    Section {
      LabeledContent("Kind") { Text(verbatim: "\(event.kind)") }
      LabeledContent("Date") { Text(verbatim: date) }
      VStack(alignment: .leading, spacing: 2) {
        Text("ID")
        Text(verbatim: event.id.hex).font(.footnote.monospaced()).foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    } header: {
      if let title { Text(title) }
    }
    EventJSONSection(json: event.json, copy: "Copy")
    Section("Relays it came from") {
      if event.relays.isEmpty { Text("None is known.").foregroundStyle(.secondary) }
      ForEach(event.relays, id: \.self) { Text(verbatim: $0.shownAddress) }
    }
  }

  /// To the second, and never beyond what a calendar can say: the number is its writer's.
  private var date: String {
    Date(timeIntervalSince1970: TimeInterval(min(max(event.createdAt, 0), 253_402_300_799)))
      .formatted(date: .abbreviated, time: .standard)
  }
}

struct EventJSONSection: View {
  let json: EventJSON
  let copy: LocalizedStringKey
  var color = UIColor.label

  var body: some View {
    Section {
      ForEach(Array(json.pieces.enumerated()), id: \.offset) { _, piece in
        EventText(text: piece, color: color).listRowSeparator(.hidden)
      }
      if json.isCut { Text("This is only its start. A copy has all of it.").foregroundStyle(.secondary) }
      Button(copy, systemImage: "doc.on.doc") { UIPasteboard.general.string = json.raw }
        .accessibilityIdentifier("event.copy")
    }
  }
}
