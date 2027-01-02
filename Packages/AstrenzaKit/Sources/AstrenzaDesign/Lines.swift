import SwiftUI

/// What went wrong, where it went wrong: under a field, in a section of its own. Red alone says nothing to those who
/// do not see it, so it has a sign, the same one for the same thing.
public struct ProblemLine: View {
  public enum Kind: Sendable {
    /// It was tried and failed.
    case failed
    /// What was entered is not taken.
    case refused
    /// It waits on this phone: a message, a post.
    case notSent

    var symbol: String {
      switch self {
      case .failed: "exclamationmark.triangle"
      case .refused: "xmark.octagon"
      case .notSent: "exclamationmark.circle"
      }
    }
  }

  let text: Text
  let kind: Kind
  let letters: Letters

  public init(_ text: Text, kind: Kind = .failed, letters: Letters = .noticeText) {
    (self.text, self.kind, self.letters) = (text, kind, letters)
  }

  /// Words that are written already, in the reader's language or in a relay's.
  @_disfavoredOverload
  public init(_ words: String, kind: Kind = .failed, letters: Letters = .noticeText) {
    self.init(Text(verbatim: words), kind: kind, letters: letters)
  }

  public var body: some View {
    Label {
      text
    } icon: {
      Image(systemName: kind.symbol).foregroundStyle(.errorSign)
    }
    .font(.role(letters))
    .foregroundStyle(.errorText)
    .accessibilityElement(children: .combine)
  }
}

/// A section with nothing in it: grey words, no sign. A whole screen with nothing in it is a `ContentUnavailableView`.
public struct EmptyLine: View {
  let text: Text

  public init(_ text: Text) { self.text = text }

  public var body: some View { text.foregroundStyle(.textSecondary) }
}

/// The words below a section of a form, in the grey of the app: the system's own is too pale for letters this small. Made
/// by `Section`'s `note:`.
public struct SectionNote<Words: View>: View {
  let words: Words

  public var body: some View { words.foregroundStyle(.textSecondary) }
}

extension Section where Parent: View, Content: View {
  @MainActor public init<Words: View>(
    @ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent, @ViewBuilder note: () -> Words
  ) where Footer == SectionNote<Words> {
    self.init(content: content, header: header, footer: { SectionNote(words: note()) })
  }
}

extension Section where Parent == EmptyView, Content: View {
  @MainActor public init<Words: View>(
    @ViewBuilder content: () -> Content, @ViewBuilder note: () -> Words
  ) where Footer == SectionNote<Words> {
    self.init(content: content, footer: { SectionNote(words: note()) })
  }
}
