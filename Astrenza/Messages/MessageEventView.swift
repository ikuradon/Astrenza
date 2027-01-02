import AstrenzaDesign
import DirectMessages
import SwiftUI

/// "Show event" for a message (docs/spec.md, "Show event"): first the event as the relays have it, encrypted. What was in
/// it is read only at a tap, by this view alone, and goes with the sheet: it is written nowhere and part of no
/// diagnostics.
struct MessageEventView: View {
  let message: ShownMessage
  let model: ConversationModel
  @State private var event: ShownEvent?
  @State private var isLoaded = false
  @State private var decrypted: EventJSON?

  var body: some View {
    EventSheet {
      if let event {
        EventSections(event: event, title: "As the relays have it")
      } else if isLoaded {
        Text("Its own copy has not come back from a relay yet.").foregroundStyle(.textSecondary)
      }
      if isLoaded { opened }
    }
    .task {
      if let found = try? await model.messages.box?.event(of: message.id, in: model.conversation) {
        event = await Task.detached { ShownEvent(found.event, from: found.relays) }.value
      }
      isLoaded = true
    }
  }

  @ViewBuilder private var opened: some View {
    Section {
      if decrypted == nil {
        Button("Show the decrypted text", systemImage: "lock.open") { Task { await open() } }
          .accessibilityIdentifier("event.decrypted.show")
      }
    } header: {
      Text("Decrypted on this device")
    } note: {
      Text("Only you and those you write with can read this part. It has no signature of its own.")
    }
    if let decrypted {
      EventJSONSection(json: decrypted, copy: "Copy decrypted text", color: Meaning.warning.text.uiColor)
    }
  }

  private func open() async {
    guard let json = try? await model.messages.box?.decryptedEvent(of: message.id, in: model.conversation) else {
      return
    }
    decrypted = await Task.detached { EventJSON(json) }.value
  }
}
