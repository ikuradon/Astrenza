import AstrenzaDesign
import Compose
import NostrKit
import SwiftUI
import TimelineSources

/// Letters that look otherwise for what is selected (docs/spec.md, "The composer").
extension ComposerModel {
  /// A word of what is selected, to show each style on; nil: nothing is selected that a style changes.
  var letterSample: String? {
    guard let range = selected, !range.isEmpty else { return nil }
    return draft.letterSample(in: range, own: ownEmoji)
  }

  /// What is selected in letters of `style`; nil: plain ones. It stays selected, to try another one.
  func write(in style: LetterStyle?) {
    ComposerTextEdit.endConversion()
    guard let range = selected, !range.isEmpty else { return }
    let new = draft.letters(in: range, as: style, own: ownEmoji)
    if new != text[range] { put(new, in: range, staysSelected: true) }
  }
}

/// The styles in the place of the tools, as high as they are, each shown on what is selected.
struct ComposerLetterStrip: View {
  let model: ComposerModel
  let sample: String
  let write: (@escaping () -> Void) -> Void
  let close: () -> Void

  private static let note: CGFloat = 16

  var body: some View {
    HStack(spacing: 0) {
      Button(action: close) { ComposerToolLabel(title: "Close", symbol: "xmark.circle.fill") }
        .foregroundStyle(.textSecondary)
        .accessibilityIdentifier("composer.letters.close")
      VStack(alignment: .leading, spacing: 0) {
        ScrollView(.horizontal) {
          HStack(spacing: 0) {
            cell(Text("Normal", comment: "Letters as they are typed, to take a style of letters back"), nil)
              .accessibilityIdentifier("composer.letters.normal")
            ForEach(LetterStyle.allCases, id: \.self) { style in
              cell(Text(verbatim: LetterStyle.write(sample, in: style)), style)
                .accessibilityLabel(style.name)
                .accessibilityIdentifier("composer.letters.style")
            }
          }
        }
        .scrollIndicators(.hidden)
        Text("Screen readers may not read these letters.")
          .font(.role(.smallest))
          .foregroundStyle(.textSecondary)
          .lineLimit(1)
          .shrinks(.smallest)
          .padding(.leading, 10)
          .frame(height: Self.note, alignment: .top)
      }
    }
    .padding(.leading, 6)
    // To be read at a glance, in a row that does not grow.
    .dynamicTypeSize(...DynamicTypeSize.large)
    .task(id: model.writer.account) { await model.writer.emoji.readLists() }
  }

  private func cell(_ text: Text, _ style: LetterStyle?) -> some View {
    Button {
      write { model.write(in: style) }
    } label: {
      text
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(minWidth: 44)
        .frame(height: ComposerToolBar.height - Self.note)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

extension LetterStyle {
  /// For those who do not see it.
  fileprivate var name: Text {
    switch self {
    case .bold: Text("Bold", comment: "A style of letters, read by VoiceOver")
    case .italic: Text("Italic", comment: "A style of letters, read by VoiceOver")
    case .boldItalic: Text("Bold italic", comment: "A style of letters, read by VoiceOver")
    case .serifBold: Text("Bold with serifs", comment: "A style of letters, read by VoiceOver")
    case .serifItalic: Text("Italic with serifs", comment: "A style of letters, read by VoiceOver")
    case .script: Text("Handwriting", comment: "A style of letters, read by VoiceOver")
    case .fraktur: Text("Blackletter", comment: "A style of letters, read by VoiceOver")
    case .doubleStruck: Text("Outlined", comment: "A style of letters, read by VoiceOver")
    case .monospace: Text("Typewriter", comment: "A style of letters, read by VoiceOver")
    case .circled: Text("In circles", comment: "A style of letters, read by VoiceOver")
    case .wide: Text("Wide", comment: "A style of letters, read by VoiceOver")
    }
  }
}
