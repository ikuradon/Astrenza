import Foundation

/// Whole sentences after one another, for a message made of several. Japanese writes no space between them.
enum Sentences {
  static func joined(_ sentences: [String]) -> String {
    let sentences = sentences.filter { !$0.isEmpty }
    guard let first = sentences.first else { return "" }
    return sentences.dropFirst().reduce(first) {
      String(localized: "\($0) \($1)", comment: "Two whole sentences, one after the other")
    }
  }

  static func joined(_ sentences: String...) -> String { joined(sentences) }
}
