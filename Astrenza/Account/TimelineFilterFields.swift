import Compose
import NostrKit
import RelayCore
import SwiftUI
import SyncCore

/// The sections of a timeline that asks relays or by an own filter (docs/spec.md, "Timelines"): the relays, and what the
/// posts must have, as fields or as text.
struct TimelineFilterFields: View {
  let timelines: TimelinesModel
  @Binding var draft: FilterDraft
  @Bindable var person: PersonEntry
  @Binding var newRelay: String
  /// Why the relay typed was not added.
  @Binding var refusal: String?

  var body: some View {
    relays
    // Above the fields it takes the place of: under them it would leave the screen as they go.
    Section {
      asText
    } header: {
      Text("Filter")
    } footer: {
      textFooter
    }
    if !draft.isText {
      TimelineSearchSection(timelines: timelines, draft: $draft)
      people
      Section("Hashtags") {
        TimelineFormField(
          name: "filter.hashtags", label: String(localized: "Hashtags"), prompt: String(localized: "#one #another"),
          text: $draft.fields.hashtags, problem: TimelineForm.problem(withHashtags: draft.fields.hashtags))
      }
      Section {
        Toggle("Only posts that name you", isOn: $draft.fields.namesAccount)
          .accessibilityIdentifier("timelines.filter.namesAccount")
        Toggle("With reposts", isOn: $draft.fields.hasReposts)
          .accessibilityIdentifier("timelines.filter.reposts")
      }
    }
  }

  // MARK: Relays

  private var relays: some View {
    Section {
      ForEach(draft.relays, id: \.self) { relay in
        EntryRow(title: RelayURL.displayForm(of: relay.string), isAddress: true) {
          draft.relays.removeAll { $0 == relay }
        }
      }
      if draft.relays.count < PostFilter.relayLimit {
        TimelineFormField(
          name: "filter.relay", label: String(localized: "New relay"), prompt: "wss://relay.example.com",
          text: $newRelay, problem: refusal, submit: addRelay
        )
        .keyboardType(.URL)
        AddButton(name: "relay", isEmpty: newRelay.allSatisfy(\.isWhitespace), add: addRelay)
      }
    } header: {
      Text("Relays")
    } footer: {
      // The words go to the relays named, and to those only: that is a wish of its own.
      if timelines.readsOwnRelaysOnly(), !draft.isSearch {
        Text(
          """
          Up to \(PostFilter.relayLimit). “My relays only” is chosen in Settings, under Reading and data: a relay \
          that is not among those you read from is left out.
          """)
      } else {
        Text(
          """
          Up to \(PostFilter.relayLimit). A relay that wants you to sign in is left out, unless it is one of yours or \
          you allowed it before.
          """)
      }
    }
    .onChange(of: newRelay) { _, new in if !new.isEmpty { refusal = nil } }
  }

  private func addRelay() { (refusal, newRelay) = draft.addRelay(newRelay) }

  // MARK: People

  private var people: some View {
    Section("People") {
      ForEach(draft.fields.people, id: \.self) { person in
        EntryRow(title: timelines.name(of: person)) { draft.fields.people.removeAll { $0 == person } }
          .task(id: person) { timelines.readName(of: person) }
      }
      TimelineFormField(
        name: "filter.person", label: String(localized: "Person"),
        prompt: String(localized: "npub or name@example.com"), text: $person.text, problem: person.problem,
        submit: addPerson)
      AddButton(name: "person", isEmpty: person.isEmpty, isBusy: person.isLooking, add: addPerson)
    }
  }

  private func addPerson() {
    person.find(with: timelines) { found in
      if !draft.fields.people.contains(found) { draft.fields.people.append(found) }
      person.text = ""
    }
  }

  // MARK: As text

  @ViewBuilder private var asText: some View {
    Toggle("Show as text", isOn: Binding(get: { draft.isText }, set: { draft.showAsText($0) }))
      .disabled(!draft.hasFields)
      .accessibilityIdentifier("timelines.filter.asText")
    if let text = draft.text {
      if let problem = draft.problem {
        Text(verbatim: problem.message)
          .font(.footnote)
          .foregroundStyle(.red)
          .accessibilityIdentifier("timelines.filter.text.problem")
      }
      KeylessField(
        text: Binding(get: { text }, set: { draft.write($0) }), refuses: FilterDraft.refusesToKeep
      ) {
        TextField(
          text: Binding(get: { draft.text ?? "" }, set: { draft.write($0) }),
          prompt: Text(verbatim: ##"{"kinds":[1],"#t":["nostr"]}"##), axis: .vertical
        ) {
          Text("Filter as text")
        }
        .font(.callout.monospaced())
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityIdentifier("timelines.filter.text")
      }
      SearchDestinationNote(timelines: timelines, draft: draft)
      ForEach(draft.leftOut, id: \.self) { part in
        Label(part.message, systemImage: "info.circle")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("timelines.filter.leftOut")
      }
    }
  }

  @ViewBuilder private var textFooter: some View {
    if draft.isText, draft.problem == nil, !draft.hasFields {
      Text("A filter in JSON, as Nostr's NIP-01 has it. This one asks for more than the form can show.")
    } else {
      Text("A filter in JSON, as Nostr's NIP-01 has it, to edit, copy or paste.")
    }
  }
}

extension FilterDraft {
  /// The relay typed goes on the list. Returns why it does not, and what stays in the field.
  @MainActor mutating func addRelay(_ typed: String) -> (refusal: String?, left: String) {
    let address = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty else { return (nil, "") }
    let listed = relays.map { RelayListEntry(url: $0.string, read: true, write: false) }
    do throws(OwnRelays.Refusal) {
      let entry = try OwnRelays.entry(address, addedTo: listed, limit: PostFilter.relayLimit)
      guard let relay = RelayURL(normalizing: entry.url).flatMap(PostFilter.usable) else { throw .unusable }
      relays.append(relay)
      return (nil, "")
    } catch {
      guard error == .index else {
        return (OwnRelaysModel.message(error, address, limit: PostFilter.relayLimit), typed)
      }
      return (String(localized: "Not added: this relay only holds profiles and lists, no posts."), typed)
    }
  }
}

/// A relay or a person named, with its remove button.
private struct EntryRow: View {
  let title: String
  var isAddress = false
  let remove: () -> Void

  var body: some View {
    HStack {
      Text(verbatim: title)
        .font(isAddress ? .callout.monospaced() : .body)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("timelines.filter.entry")
      Spacer(minLength: 8)
      Button("Remove \(title)", systemImage: "minus.circle.fill", role: .destructive, action: remove)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .accessibilityIdentifier("timelines.filter.remove")
    }
  }
}

/// A row of its own under the field, so that it has room at every text size.
private struct AddButton: View {
  let name: String
  let isEmpty: Bool
  var isBusy = false
  let add: () -> Void

  var body: some View {
    HStack {
      Button("Add", action: add)
        .disabled(isEmpty || isBusy)
        .accessibilityIdentifier("timelines.filter.add.\(name)")
      if isBusy {
        Spacer()
        ProgressView()
      }
    }
  }
}

extension PostFilter.Problem {
  @MainActor fileprivate var message: String {
    switch self {
    case .unreadable: String(localized: "This is not a filter in JSON.")
    case .invalid(let field): String(localized: "“\(NotSentSection.line(field))” has a value that cannot be used.")
    case .unknown(let field): String(localized: "A filter has no field “\(NotSentSection.line(field))”.")
    case .notForTimelines(let field):
      String(localized: "“\(NotSentSection.line(field))” cannot be used for a timeline.")
    case .several: String(localized: "A timeline has one filter only.")
    case .noPosts: String(localized: "A timeline shows posts (kind 1) and reposts (kind 6). This asks for neither.")
    case .tooLong: String(localized: "This names more than \(PostFilter.valueLimit) people and tags.")
    }
  }
}

extension PostFilter.LeftOut {
  fileprivate var message: String {
    switch self {
    case .kinds: String(localized: "Only posts (kind 1) and reposts (kind 6) show. The other kinds are left out.")
    case .range: String(localized: "Times and the limit are left out: the timeline loads older posts by itself.")
    }
  }
}
