import Foundation
import Testing

/// The String Catalog (docs/localisation.md) is whole: every text has its Japanese, which takes what the English takes,
/// and the texts of the package, which no build extracts, are in it.
struct CatalogTests {
  private typealias Unit = [String: String]

  private struct Entry {
    let key: String
    let english: [String]
    let japanese: [String]
  }

  private static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

  @Test(arguments: ["Localizable", "InfoPlist"])
  func everyTextIsThereInJapanese(_ table: String) throws {
    let entries = try Self.entries(of: table)
    #expect(!entries.isEmpty)
    for entry in entries {
      #expect(!entry.japanese.isEmpty && !entry.japanese.contains(""), "no Japanese for: \(entry.key)")
      for text in entry.english + entry.japanese {
        #expect(Self.placeholders(of: text) == Self.placeholders(of: entry.english[0]), "\(entry.key): \(text)")
      }
    }
  }

  /// Words docs/localisation.md rules out. 「閲覧中のアカウント」 reads as somebody else's, the one being looked at: the
  /// question whether a relay may learn who the user is would be answered wrongly.
  @Test(arguments: ["閲覧中のアカウント", "あなた", "貼り付け", "この電話", "このデバイス", "申し訳", "サーバー", "ユーザー", "！"])
  func noJapaneseHasAWordTheGuideRulesOut(_ word: String) throws {
    let found = try Self.entries(of: "Localizable").filter { $0.japanese.contains { $0.contains(word) } }
    #expect(found.map(\.key) == [])
  }

  /// `String(localized:)` of the package reads the app's catalog, and a key that is missing there stays English
  /// without a word.
  @Test func theTextsOfThePackageAreInTheCatalog() throws {
    let keys = Set(try Self.entries(of: "Localizable").map { Self.pattern(ofKey: $0.key) })
    let sources = Self.repository.appending(path: "Packages/AstrenzaKit/Sources")
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var count = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      let source = try String(contentsOf: file, encoding: .utf8)
      for start in source.ranges(of: /String\(\s*localized:\s*"/) {
        let pattern = Self.pattern(ofLiteral: source[start.upperBound...])
        #expect(keys.contains(pattern), "\(file.lastPathComponent): \(pattern)")
        count += 1
      }
    }
    #expect(count > 20)
  }

  private static func entries(of table: String) throws -> [Entry] {
    let data = try Data(contentsOf: repository.appending(path: "Astrenza/\(table).xcstrings"))
    let file = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try #require(file["strings"] as? [String: [String: Any]])
    return strings.compactMap { key, entry in
      guard entry["shouldTranslate"] as? Bool != false else { return nil }
      let localizations = entry["localizations"] as? [String: Any]
      let english = localizations?["en"].map(texts) ?? []
      return Entry(
        key: key, english: english.isEmpty ? [key] : english, japanese: localizations?["ja"].map(texts) ?? [])
    }
  }

  /// The one text, or those of its variations. Words that follow a number of their own (`%#@name@`) stand as that number.
  private static func texts(_ value: Any) -> [String] {
    guard let value = value as? [String: Any] else { return [] }
    if let unit = value["stringUnit"] as? Unit {
      let words = value["substitutions"] as? [String: [String: Any]] ?? [:]
      return [
        words.reduce(unit["value"] ?? "") { text, words in
          text.replacing("%#@\(words.key)@", with: "%\(words.value["argNum"] as? Int ?? 1)$lld")
        }
      ]
    }
    return value.values.flatMap(texts)
  }

  /// Which argument is taken as what, whatever their order in the text.
  private static func placeholders(of text: String) -> [Int: String] {
    var found: [Int: String] = [:]
    for match in text.matches(of: /%(?:(\d+)\$)?(@|lld)/) {
      found[match.1.flatMap { Int($0) } ?? found.count + 1] = String(match.2)
    }
    return found
  }

  private static func pattern(ofKey key: String) -> String { key.replacing(/%(@|lld)/, with: "%") }

  /// The literal up to its closing quote, with every interpolation as "%".
  private static func pattern(ofLiteral source: Substring) -> String {
    var pattern = ""
    var rest = source
    while let character = rest.popFirst(), character != "\"" {
      guard character == "\\" else {
        pattern.append(character)
        continue
      }
      guard rest.popFirst() == "(" else { continue }
      var depth = 1
      while depth > 0, let next = rest.popFirst() {
        if next == "(" { depth += 1 } else if next == ")" { depth -= 1 }
      }
      pattern.append("%")
    }
    return pattern
  }
}
