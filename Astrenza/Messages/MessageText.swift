import Foundation
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The text of a message, with its links to tap and the people it names by their names. Of those no picture is loaded:
/// a stranger can name anybody.
struct MessageText: View {
  let text: String
  let people: MessagePeople
  let open: (URL) -> OpenURLAction.Result
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// More than this, in characters or in lines of its own, does not show in a bubble: about a screen of text.
  private static let characterLimit = 1_000
  private static let lineLimit = 20

  /// The start of a text too long for a bubble, or nil for one that shows as a whole. It depends on the text alone, so a
  /// bubble never changes its height because of it.
  static func start(of text: String) -> String? {
    let end = text.index(text.startIndex, offsetBy: characterLimit, limitedBy: text.endIndex) ?? text.endIndex
    var start = text[..<end]
    let lines = start.split(separator: "\n", maxSplits: lineLimit, omittingEmptySubsequences: false)
    if lines.count > lineLimit { start = text[..<lines[lineLimit].startIndex] }
    guard start.endIndex < text.endIndex else { return nil }
    // Not inside a word or an address: half a link would lead somewhere else.
    let whole = start.lastIndex { $0.isWhitespace || !$0.isASCII }.map { start[...$0] }
    if let whole, !whole.isEmpty { start = whole }
    return start.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
  }

  var body: some View {
    let runs = HomeTextRun.runs(of: text)
    let named = runs.compactMap { run -> PublicKey? in if case .mention(let person) = run { person } else { nil } }
    let names = Dictionary(named.map { ($0, people.name(of: $0)) }) { name, _ in name }
    HomeRichText.text(runs, names: names, style: .body, size: dynamicTypeSize) { _ in nil }
      .fixedSize(horizontal: false, vertical: true)
      .environment(\.openURL, OpenURLAction(handler: open))
      .task { people.show(named, onlyNames: true) }
  }
}
