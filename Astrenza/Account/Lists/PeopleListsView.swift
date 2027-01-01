import HomeTimeline
import NostrKit
import SwiftUI
import SyncCore
import TimelineSources

/// The account's own lists (docs/spec.md, "Lists"), from "Edit timelines": to make one and to open one.
struct PeopleListsView: View {
  let model: PeopleListsModel
  let timelines: TimelinesModel
  let people: MessagePeople

  var body: some View {
    List {
      Section {
        ForEach(model.lists) { list in
          NavigationLink {
            PeopleListView(model: model, address: list.address, timelines: timelines, people: people)
          } label: {
            ListLines(list: list)
          }
          .accessibilityIdentifier("lists.list")
        }
        ListsState(model: model)
      } footer: {
        Text(
          """
          Everybody can see your lists and who is on them. Nobody is told. Other apps show them as “follow sets” or \
          “starter packs”.
          """)
      }
      if model.canWrite { Section { NewListField(model: model) } }
    }
    .saysWhatListsNeed(model)
    .navigationTitle("Your lists")
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.open() }
  }
}

/// One list: its name, who is on it, its timeline, and deleting it.
private struct PeopleListView: View {
  let model: PeopleListsModel
  let address: EventCoordinate
  let timelines: TimelinesModel
  let people: MessagePeople
  @State private var title = ""
  @State private var asksToDelete = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      if let list = model.list(at: address) {
        if model.canWrite { nameSection(list) }
        timelineSection
        peopleSection(list)
        if model.canWrite { deleteSection(list) }
      }
    }
    .disabled(model.changing.contains(address))
    .saysWhatListsNeed(model)
    .navigationTitle(Text(verbatim: model.list(at: address)?.shownTitle ?? ""))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if model.changing.contains(address) { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
    }
    .onAppear { title = model.list(at: address)?.title ?? "" }
    // A newer version from the relays: its name is offered to be written over only when nobody typed another.
    .onChange(of: model.list(at: address)?.title) { old, new in
      if title == old ?? "" { title = new ?? "" }
    }
  }

  private func nameSection(_ list: PeopleList) -> some View {
    Section("Name") {
      KeylessField(text: $title, instead: list.title ?? "") {
        HStack {
          TextField("Name", text: $title)
            .submitLabel(.done)
            .onSubmit { rename(list) }
            .holdsWriting(title != list.title ?? "")
            .accessibilityIdentifier("list.name")
          if let new = PeopleListsModel.title(title), new != list.title {
            Button("Save") { rename(list) }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("list.rename")
          }
        }
      }
    }
  }

  private var timelineSection: some View {
    Section {
      let isTimeline = timelines.shows(.list(address))
      Button(
        isTimeline ? "This is in timelines" : "Add to timelines", systemImage: "rectangle.stack.badge.plus"
      ) { timelines.add(.own(.list(address))) }
      .disabled(isTimeline)
      .accessibilityIdentifier("list.addTimeline")
    }
  }

  private func peopleSection(_ list: PeopleList) -> some View {
    Section {
      ForEach(list.people, id: \.self) { person in
        HStack {
          ListedPersonRow(person: person, people: people)
          if model.canWrite {
            Button("Remove \(people.name(of: person))", systemImage: "minus.circle.fill", role: .destructive) {
              Task { await model.put(person, on: list, false) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("list.remove")
          }
        }
      }
      if list.people.isEmpty { Text("Nobody yet").foregroundStyle(.secondary) }
      if list.hasPrivatePart {
        Label(ListLines.hidesPeople, systemImage: "lock")
          .foregroundStyle(.secondary)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("list.private")
      }
    } header: {
      Text("\(list.people.count) people")
    } footer: {
      if model.canWrite { Text("Add people from the menu of their profile.") }
    }
  }

  private func deleteSection(_ list: PeopleList) -> some View {
    Section {
      Button("Delete list", role: .destructive) { asksToDelete = true }
        .accessibilityIdentifier("list.delete")
        .confirmationDialog("Delete this list?", isPresented: $asksToDelete, titleVisibility: .visible) {
          Button("Delete list", role: .destructive) { delete(list) }
        } message: {
          Text("Relays are asked to delete it, and its timeline goes with it.")
        }
    }
  }

  private func rename(_ list: PeopleList) {
    Task { await model.rename(list, to: title) }
  }

  private func delete(_ list: PeopleList) {
    Task {
      guard await model.delete(list) else { return }
      timelines.deleteTimelines(of: address)
      dismiss()
    }
  }
}

/// Somebody on a list, as people are listed elsewhere. The address is what their profile says, so it has no mark.
struct ListedPersonRow: View {
  let person: PublicKey
  let people: MessagePeople
  var identifier = "list.person"
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    let profile = people.profile(of: person)
    HStack(spacing: 12) {
      HomeAvatarCircle(author: person, profile: profile, picturesReady: 0, size: size, pictures: people.pictures)
      HomePersonLines(person: person, profile: profile, picturesReady: 0, verdict: nil)
      Spacer(minLength: 0)
    }
    .lineLimit(1)
    .task(id: person) { people.show([person]) }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(identifier)
  }
}
