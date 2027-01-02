import AstrenzaDesign
import NostrKit
import SwiftUI

/// The sheet of "Add to a list" in a person's menu (docs/spec.md, "Lists"): the account's lists, ticked where the person
/// is on them. A tap writes the change.
struct AddToListView: View {
  let model: PeopleListsModel
  let person: ListedPerson
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(model.lists) { row($0) }
          ListsState(model: model)
        } header: {
          Text(verbatim: person.name)
        } note: {
          Text("Everybody can see your lists and who is on them. Nobody is told.")
        }
        Section { NewListField(model: model, people: [person.id]) }
      }
      .saysWhatListsNeed(model)
      .navigationTitle("Lists")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("lists.done")
        }
      }
    }
    .task { await model.open() }
  }

  private func row(_ list: PeopleList) -> some View {
    let isIn = model.people(on: list).contains(person.id)
    return Button {
      Task { await model.put(person, on: list, !isIn) }
    } label: {
      HStack {
        ListLines(list: list)
        Spacer()
        if model.changing.contains(list.address) {
          ProgressView()
        } else {
          Image(systemName: isIn ? "checkmark.circle.fill" : "circle")
            .imageScale(.large)
            .foregroundStyle(isIn ? AnyShapeStyle(.tint) : AnyShapeStyle(.textSecondary))
            .accessibilityHidden(true)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(model.changing.contains(list.address))
    .accessibilityAddTraits(isIn ? .isSelected : [])
    .accessibilityIdentifier("lists.list")
  }
}
