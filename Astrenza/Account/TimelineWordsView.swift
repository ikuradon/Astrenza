import HomeTimeline
import SwiftUI
import TimelineSources

/// "Edit timelines", "Words": the words of a new timeline (docs/spec.md, "Timelines").
struct TimelineWordsView: View {
  let timelines: TimelinesModel
  @State private var text = ""
  /// Counts the keys taken out of the field: a new field forgets what the old one could undo to.
  @State private var keysTaken = 0
  @State private var keyRefused = false
  @FocusState private var isTyping: Bool
  @Environment(\.dismiss) private var dismiss

  private var words: SearchWords? { SearchWords(text) }

  var body: some View {
    Form {
      Section {
        TextField("Words", text: $text)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.done)
          .focused($isTyping)
          .onSubmit(add)
          .accessibilityIdentifier("timelines.words")
          .id(keysTaken)
      } footer: {
        VStack(alignment: .leading, spacing: 8) {
          if keyRefused {
            Text("That could be a private key. It was taken out of the field and not kept. Never give it to anyone.")
              .foregroundStyle(.red)
              .accessibilityIdentifier("timelines.keyRefused")
          }
          Text(
            """
            Shows the posts of Home whose text has all of these words. Capital letters make no difference, and a word \
            may be part of a longer one.
            """)
        }
      }
    }
    .navigationTitle("Words")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Add", action: add).disabled(words == nil).accessibilityIdentifier("timelines.words.add")
      }
    }
    .onAppear { isTyping = true }
    .onChange(of: text) {
      guard SearchTerm.refusesToKeep(text) else {
        if !text.isEmpty { keyRefused = false }
        return
      }
      (text, keyRefused, keysTaken) = ("", true, keysTaken + 1)
    }
  }

  private func add() {
    guard let words, !SearchTerm.refusesToKeep(text) else { return }
    timelines.add(.words(words))
    dismiss()
  }
}
