import AstrenzaDesign
import SwiftUI

/// The heading of a list on a page that has more than that list, with "Edit" at its end: it shows the minus signs of the
/// list. A swipe on a row deletes without it. A list with a page or a sheet of its own has "Edit" in the bar.
struct EditableHeader: View {
  let title: Text
  @Binding var editMode: EditMode
  /// There is something to take out, and somebody who may.
  let canEdit: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      title
      Spacer(minLength: Space.usual)
      if canEdit {
        Button(editMode == .active ? "Done" : "Edit") {
          withAnimation(Motion.move.animation) { editMode = editMode == .active ? .inactive : .active }
        }
        .font(.role(.rowText))
        .buttonStyle(.quiet)
        .accessibilityIdentifier("list.edit")
      }
    }
  }
}

extension View {
  /// On the form with such lists. `isEmpty`: nothing is left to take out, which ends the editing.
  func editsLists(_ editMode: Binding<EditMode>, isEmpty: Bool) -> some View {
    environment(\.editMode, editMode)
      .onChange(of: isEmpty) { _, isEmpty in if isEmpty { editMode.wrappedValue = .inactive } }
  }
}
