import Foundation

/// A muted regular expression, without case, over a text as it was written. A pattern may take practically forever on
/// some text ("(a+)+$"), and others choose the texts, so a search is stopped after a fixed number of steps.
struct MutePattern: Sendable {
  /// Steps are counted, not time: the same posts are muted on a busy phone. One report comes after each 10,000 of them;
  /// a hundred take some 10 ms, and are enough for a list of thirty words over the longest text searched.
  static let maximumReports = 100

  let source: String
  private let expression: NSRegularExpression

  init(_ pattern: String) throws(MuteRefusal) {
    guard let alone = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
      throw .invalidPattern
    }
    let isFound = { (text: String) in
      alone.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }
    // Found in nothing, or in any single character, as "." is.
    guard !isFound(""), !["a", "0", "あ"].allSatisfy(isFound) else { throw .matchesEverything }
    // One match from the start of the text that skips to the pattern: a search of its own would also report every place
    // it tries, and use the reports up on a long harmless text.
    let search = "\\A[\\s\\S]*?(?:\(Self.withoutLeadingAny(pattern)))"
    guard let expression = try? NSRegularExpression(pattern: search, options: .caseInsensitive) else {
      throw .invalidPattern
    }
    source = pattern
    self.expression = expression
  }

  /// A ".*" in front finds nothing more, and makes every place of a long line cost the whole line.
  private static func withoutLeadingAny(_ pattern: String) -> Substring {
    let rest = pattern.dropFirst(2)
    guard pattern.hasPrefix(".*"), let next = rest.first, !"*+?{".contains(next) else { return pattern[...] }
    return rest
  }

  enum Verdict {
    case found
    case notFound
    case stopped
  }

  func search(_ text: String) -> Verdict {
    var reports = 0
    var found = false
    let range = NSRange(location: 0, length: min(text.utf16.count, MuteText.maximumLength))
    expression.enumerateMatches(in: text, options: [.reportProgress, .reportCompletion], range: range) {
      result, flags, stop in
      if result != nil {
        found = true
        stop.pointee = true
      } else if flags.contains(.internalError) {
        reports = Self.maximumReports
      } else if flags.contains(.progress) {
        reports += 1
        if reports >= Self.maximumReports { stop.pointee = true }
      }
    }
    if found { return .found }
    return reports >= Self.maximumReports ? .stopped : .notFound
  }
}
