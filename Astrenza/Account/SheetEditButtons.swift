import AstrenzaDesign
import SwiftUI

/// The way out of a sheet with a list that can be changed: "Done" at the right, as on every sheet that only shows, and
/// "Edit" at the left. One "Done" at a time: while the list is changed it ends that.
struct SheetEditButtons: ToolbarContent {
  @Binding var editMode: EditMode
  /// Before the two names of the buttons, for the tests.
  let identifier: String
  var canEdit = true
  /// What VoiceOver adds to "Edit".
  var hint: Text?
  let close: () -> Void

  private var isEditing: Bool { editMode == .active }

  var body: some ToolbarContent {
    if canEdit, !isEditing {
      ToolbarItem(placement: .topBarLeading) {
        Button("Edit") { withAnimation(Motion.move.animation) { editMode = .active } }
          .accessibilityHint(hint ?? Text(verbatim: ""))
          .accessibilityIdentifier("\(identifier).edit")
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      Button("Done") { if isEditing { withAnimation(Motion.move.animation) { editMode = .inactive } } else { close() } }
        .accessibilityIdentifier("\(identifier).\(isEditing ? "edit" : "done")")
    }
  }
}
