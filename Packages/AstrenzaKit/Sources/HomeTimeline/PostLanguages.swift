import ContentParser
import Foundation
import NostrKit
import Synchronization

/// Tells the language of a text by its words. The device's own recogniser does, which is Apple-only and so in a shell
/// (`DeviceLanguageGuesser`).
public protocol LanguageGuesser: Sendable {
  /// A language code such as "en", and how sure that is, up to 1.
  func guess(_ text: String) -> (language: String, confidence: Double)?
}

/// The languages of the posts a timeline judges. Each post is judged once and its verdict kept here, in memory, for as
/// long as the timeline is shown: telling a language takes longer than everything else a condition asks.
public final class PostLanguages: Sendable {
  /// Without one only the scripts that say it alone are told.
  private let guesser: (any LanguageGuesser)?
  private let judged = Mutex<[EventID: Set<String>]>([:])

  public init(guesser: (any LanguageGuesser)? = nil) { self.guesser = guesser }

  /// The language of the post's text, all of them where it is written in several; empty when that is not clear.
  public func languages(of post: Event) -> Set<String> {
    if let known = judged.withLock({ $0[post.id] }) { return known }
    let found = languages(of: NoteContent(event: post))
    judged.withLock { $0[post.id] = found }
    return found
  }

  /// The languages of a text that is asked about once: nothing is kept.
  public func languages(of text: String) -> Set<String> { languages(of: NoteContent(text)) }

  private func languages(of content: NoteContent) -> Set<String> {
    var written = WrittenText()
    for word in Self.words(of: content) { written.add(word) }
    return written.languages(guesser: guesser)
  }

  /// Of a longer text only the start is judged, which says it as well.
  private static let maximumLength = 1_000
  /// A longer run without a space is no word but an address, an invoice or a token. The scripts that write no spaces
  /// are not ASCII.
  private static let longestWord = 40

  /// What the author wrote: without links, mentions, hashtags and custom emoji.
  private static func words(of content: NoteContent) -> [Substring] {
    let text = content.parts.filter { $0.kind == .text }.map { content[$0] }.joined(separator: " ")
    return text.prefix(maximumLength).split(whereSeparator: \.isWhitespace)
      .filter { $0.utf8.count <= longestWord || !$0.utf8.allSatisfy { $0 < 0x80 } }
  }
}

/// A text taken apart by its scripts. Some say their language alone; the rest is left to the guesser, each script's part
/// on its own, so a post written in two languages has both. A few letters of such a script among many others are a name
/// or an ornament, as "の" is in Chinese: they do not speak for the rest.
private struct WrittenText {
  /// Letters a part needs before a guess counts: the guess on a shorter one is sure of itself and wrong.
  private static let (fewestLetters, fewestHan) = (10, 6)
  private static let surely = 0.9

  /// The languages whose script is there.
  private var told: Set<String> = []
  /// The letters of each such script, those that stand alone included.
  private var letters: [String: Int] = [:]
  /// Letters of one script in a row, Chinese characters among kana included; `language` is `nil` for those alone.
  private var run: (language: String?, letters: Int) = (nil, 0)
  /// Text in Chinese characters, which Japanese writes too.
  private var han = Part()
  /// The text in all other scripts, its finished parts that are long enough, and the one that is being read.
  private var allOthers = Part()
  private var others: [String] = []
  private var other = Part()

  private struct Part {
    var text = ""
    var letters = 0

    mutating func add(_ scalar: Unicode.Scalar) {
      text.unicodeScalars.append(scalar)
      if scalar.properties.isAlphabetic { letters += 1 }
    }
  }

  mutating func add(_ word: Substring) {
    for scalar in word.unicodeScalars where !scalar.isPictogram { add(scalar) }
    endRun()
    if !han.text.isEmpty { han.text.append(" ") }
    if !other.text.isEmpty { other.text.append(" ") }
    if !allOthers.text.isEmpty { allOthers.text.append(" ") }
  }

  private mutating func add(_ scalar: Unicode.Scalar) {
    switch scalar.script {
    case .of(let language):
      if run.language != language, run.language != nil || language != "ja" { endRun() }
      run = (language, run.letters + 1)
      letters[language, default: 0] += 1
      endOther()
    case .han:
      if run.language != nil, run.language != "ja" { endRun() }
      run.letters += 1
      han.add(scalar)
      endOther()
    case .shared: break
    case .other:
      endRun()
      if other.letters > 0 || scalar.properties.isAlphabetic { other.add(scalar) }
      allOthers.add(scalar)
    }
  }

  /// One letter alone says nothing: "ツ" and "ω" are parts of faces, "α" is a name.
  private mutating func endRun() {
    if let language = run.language, run.letters > 1 { told.insert(language) }
    run = (nil, 0)
  }

  private mutating func endOther() {
    if other.letters >= Self.fewestLetters { others.append(other.text) }
    other = Part()
  }

  /// The script of `language` is a small part of the text. A Chinese character stands for more than a letter of an
  /// alphabet does.
  private func isRare(_ language: String) -> Bool {
    let letters = letters[language, default: 0]
    return letters * 5 < han.letters || letters * 10 < allOthers.letters
  }

  mutating func languages(guesser: (any LanguageGuesser)?) -> Set<String> {
    endOther()
    guard let guesser else { return told }
    let few = !told.isEmpty && told.allSatisfy(isRare)
    var parts: [String] = []
    if few {
      if allOthers.letters >= Self.fewestLetters { parts.append(allOthers.text) }
    } else if !others.isEmpty {
      parts.append(others.joined(separator: "\n"))
    }
    // Beside kana or Hangul they are Japanese or Korean.
    if few || told.isDisjoint(with: ["ja", "ko"]), han.letters >= Self.fewestHan { parts.append(han.text) }
    let guessed = parts.compactMap { part -> String? in
      guard let guess = guesser.guess(part), guess.confidence >= Self.surely else { return nil }
      // "zh-Hans" and "zh-Hant" are one language here.
      return String(guess.language.prefix { $0 != "-" })
    }
    // What most of it is in is not clear.
    if few, guessed.isEmpty { return [] }
    return told.union(guessed)
  }
}

private enum Script {
  /// Only this language is written in it, or hardly any other.
  case of(String)
  case han
  /// Written among several scripts, and says nothing of its own.
  case shared
  case other
}

extension Unicode.Scalar {
  /// A Chinese character, or a kana.
  var isHanOrKana: Bool {
    switch script {
    case .han, .of("ja"): true
    default: false
    }
  }

  fileprivate var script: Script {
    switch value {
    // The long-vowel and voicing marks and the middle dot, which stand in faces and between Latin words too.
    case 0x3099...0x309C, 0x30A0, 0x30FB, 0x30FC, 0xFF65, 0xFF70, 0xFF9E, 0xFF9F: .shared
    case 0x3041...0x309F, 0x30A1...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: .of("ja")
    case 0x1100...0x11FF, 0x3131...0x318E, 0xA960...0xA97F, 0xAC00...0xD7FF: .of("ko")
    case 0x3005...0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: .han
    case 0x0370...0x03FF, 0x1F00...0x1FFF: .of("el")
    case 0x0530...0x058F: .of("hy")
    case 0x0590...0x05FF: .of("he")
    case 0x0E00...0x0E7F: .of("th")
    case 0x0E80...0x0EFF: .of("lo")
    case 0x1000...0x109F: .of("my")
    case 0x10A0...0x10FF, 0x1C90...0x1CBF: .of("ka")
    case 0x1780...0x17FF: .of("km")
    default: .other
    }
  }

  /// Emoji and what joins them; digits and "#" are emoji by their property too.
  fileprivate var isPictogram: Bool {
    (value > 0xFF && properties.isEmoji) || value == 0x200D || (0xFE00...0xFE0F).contains(value)
      || (0x1F100...0x1F1FF).contains(value)
  }
}
