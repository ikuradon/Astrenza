import NostrKit
import Observation
import SwiftUI
import Sync
import TimelineSources

/// A line of text of the form.
struct TimelineFormField: View {
  /// Its identifier, after "timelines.".
  let name: String
  let label: String
  let prompt: String
  @Binding var text: String
  /// Why the text cannot be used as it is.
  var problem: String?
  /// The keyboard comes with it.
  var isFocused = false
  /// "Done" on the keyboard.
  var submit: () -> Void = {}
  @FocusState private var isTyping: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // Above the field: below it the keyboard is.
      if let problem {
        Text(verbatim: problem)
          .font(.footnote)
          .foregroundStyle(.red)
          .accessibilityIdentifier("timelines.\(name).problem")
      }
      KeylessField(text: $text) {
        TextField(prompt, text: $text)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.done)
          .focused($isTyping)
          .onSubmit(submit)
          .accessibilityLabel(Text(verbatim: label))
          .accessibilityIdentifier("timelines.\(name)")
      }
    }
    .onAppear { if isFocused { isTyping = true } }
  }
}

/// Somebody typed as an npub or a NIP-05 address, whose domain is asked whom it names.
@MainActor @Observable
final class PersonEntry {
  var text = "" {
    didSet {
      guard text != oldValue else { return }
      lookup?.cancel()
      (lookup, problem) = (nil, text.isEmpty ? problem : nil)
    }
  }
  /// Why the text names nobody.
  var problem: String?
  private var lookup: Task<Void, Never>?

  var isLooking: Bool { lookup != nil }
  var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

  private static let namesNobody = String(localized: "Enter an npub, or an address such as name@example.com.")

  func find(with timelines: TimelinesModel, found: @escaping @MainActor (PublicKey) -> Void) {
    guard lookup == nil else { return }
    switch SearchTerm(text) {
    case .person(let person): found(person)
    case .address(let address, _):
      problem = nil
      lookup = Task {
        do throws(AccountEntry.Failure) {
          let person = try await timelines.lookUp("\(address)")
          if !Task.isCancelled { found(person) }
        } catch {
          guard !Task.isCancelled else { return }
          problem = if case .lookup = error { EntryProblem(error).message } else { Self.namesNobody }
        }
        // A cancelled one is forgotten already, and there may be another by now.
        if !Task.isCancelled { lookup = nil }
      }
    default: problem = Self.namesNobody
    }
  }

  /// The form asks for something else now: nothing of this counts there.
  func clear() {
    stop()
    (text, problem) = ("", nil)
  }

  /// The form went away.
  func stop() {
    lookup?.cancel()
    lookup = nil
  }
}
