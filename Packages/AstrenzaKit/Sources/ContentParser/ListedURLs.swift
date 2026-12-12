/// The `imeta` URLs the run rule would not give whole (they hold characters a URL in text cannot, end in what it
/// leaves out, or have an authority it does not take), compared by bytes at URL starts within a budget (decision 0002,
/// "Content parser").
struct ListedURLs {
  /// Longest first, each once.
  private let urls: [[UInt8]]
  /// Bytes left for comparing them and for looking at what follows a match; past it, the run rule alone.
  private var budget: Int
  /// Characters looked at, as the scanner counts them.
  private(set) var steps = 0

  init(_ urls: [[UInt8]], budget: Int) {
    self.urls = urls.sorted { $0.count > $1.count }
    self.budget = budget
  }

  /// The end of the longest listed URL written at `index` that what follows cannot continue (only what a URL leaves out
  /// at its end, or no URL character), and where that left-out run ends; nil for none, or once the budget is spent.
  mutating func match(in text: String, at index: String.Index, end: String.Index) -> Range<String.Index>? {
    candidates: for candidate in urls {
      var cursor = index
      for byte in candidate {
        guard spend() else { return nil }
        guard cursor < end, text.utf8[cursor] == byte else { continue candidates }
        cursor = text.utf8.index(after: cursor)
      }
      guard let urlEnd = String.Index(cursor, within: text) else { continue }
      var after = urlEnd
      while after < end, let byte = text[after].singleByte, ContentScanner.isURLByte(byte) {
        guard ContentScanner.isLeftOutAtTheEnd(byte) else { continue candidates }
        guard spend() else { return nil }
        after = text.index(after: after)
      }
      return urlEnd..<after
    }
    return nil
  }

  private mutating func spend() -> Bool {
    guard budget > 0 else { return false }
    budget -= 1
    steps += 1
    return true
  }
}
