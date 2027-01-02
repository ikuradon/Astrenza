import Foundation
import HTTPFetch
import ResolverCore
import Testing

@testable import Resolvers

/// The cards of pages that are not in UTF-8 (docs/spec.md, "A post in a list"), from the bytes a site sends. All made up.
struct PageEncodingTests {
  enum Old: String, CaseIterable {
    case shiftJIS = "Shift_JIS"
    case eucJP = "EUC-JP"
    case iso2022JP = "ISO-2022-JP"

    var encoding: String.Encoding {
      switch self {
      case .shiftJIS: .shiftJIS
      case .eucJP: .japaneseEUC
      case .iso2022JP: .iso2022JP
      }
    }
  }

  enum Said: CaseIterable { case inTheHeader, inATag, inAnOldTag, nowhere }

  static let title = "海辺の喫茶店「灯台」のマグカップ"
  static let words = "朝の光で焼いた、ふたつとない器。"

  static func html(_ title: String = title, tag: String = "", body: String = "いらっしゃいませ。") -> String {
    """
    <html><head><title>\(title)</title>\(tag)<meta property="og:description" content="\(words)"></head>
    <body><p>\(body)</p>
    """
  }

  static func card(
    _ body: some Sequence<UInt8>, header: String? = nil
  ) async -> LinkPreview? {
    let resource = HTTPSResource(body: Data(body), mediaType: "text/html", charset: header)
    guard case .read(let preview) = await LinkPreviewLoaderTests.loader(.success(resource)).preview("https://a.example")
    else { return nil }
    return preview
  }

  @Test(arguments: Old.allCases, Said.allCases)
  func aPageInAnOldEncodingHasItsWords(old: Old, said: Said) async throws {
    let tag =
      switch said {
      case .inATag: #"<meta charset="\#(old.rawValue)">"#
      case .inAnOldTag: #"<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=\#(old.rawValue.lowercased())">"#
      case .inTheHeader, .nowhere: ""
      }
    let page = try #require(Self.html(tag: tag).data(using: old.encoding))
    let card = await Self.card(page, header: said == .inTheHeader ? old.rawValue : nil)
    #expect(card?.title == Self.title && card?.description == Self.words)
  }

  /// One that does not exist, the one old servers name for every page, and others that cannot be true.
  @Test(arguments: Old.allCases, ["no-such-set", "ISO-8859-1", "utf-8", "Shift_JIS", "EUC-JP", "", "utf-16"])
  func aWrongWordAboutTheEncodingIsNotBelieved(old: Old, said: String) async throws {
    let page = try #require(Self.html(tag: #"<meta charset="\#(said)">"#).data(using: old.encoding))
    #expect(await Self.card(page, header: said)?.title == Self.title)
  }

  /// ① and ㈱, which Windows added to the table and shops write.
  @Test func theSignsOfShopsAreRead() async {
    let signs: [[UInt8]] = [
      [0x87, 0x40, 0x87, 0x8A, 0x82, 0xCC], [0xAD, 0xA1, 0xAD, 0xEA, 0xA4, 0xCE],
      [0x1B, 0x24, 0x42, 0x2D, 0x21, 0x2D, 0x6A, 0x24, 0x4E, 0x1B, 0x28, 0x42],
    ]
    for bytes in signs {
      #expect(await Self.card(Array("<title>".utf8) + bytes + Array("</title>".utf8))?.title == "①㈱の")
    }
  }

  /// The loader stops at 1 MiB, wherever that is.
  @Test(arguments: Old.allCases)
  func aLongPageCutWithinACharacterHasItsWords(old: Old) async throws {
    let long = Self.html(body: String(repeating: "波の音がきこえる。", count: 80_000))
    let page = try #require(long.data(using: old.encoding))
    for size in [LinkPreviewLoader.maximumSize, LinkPreviewLoader.maximumSize - 1] {
      #expect(await Self.card(page.prefix(size), header: old.rawValue)?.title == Self.title)
      #expect(await Self.card(page.prefix(size))?.title == Self.title)
    }
  }

  /// Whatever else is said of it, and also when the only letters beyond ASCII are a few, or an icon's.
  @Test func aPageInUTF8StaysAsItIs() async {
    #expect(await Self.card(Self.html().utf8, header: "Shift_JIS")?.title == Self.title)
    #expect(await Self.card("<title>Café \u{E001}</title>".utf8, header: "ISO-8859-1")?.title == "Café \u{E001}")
    // Its last character whole, and cut by the end of the load.
    for cut in 0..<4 {
      let page = Array("<title>Café</title>🌊".utf8).dropLast(cut)
      #expect(await Self.card(page, header: "utf-8")?.title == "Café", "\(cut) bytes short")
    }
    #expect(await Self.card("<title>Café</title>é".utf8.dropLast())?.title == "Café")
    let wide = "\u{FEFF}<title>灯台</title>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    #expect(await Self.card(wide)?.title == "灯台")
  }

  @Test func aWesternPageHasItsAccents() async throws {
    let page = try #require("<title>Café “Übersee”</title>".data(using: .windowsCP1252))
    #expect(await Self.card(page)?.title == "Café “Übersee”")
    #expect(await Self.card(page, header: "ISO-8859-1")?.title == "Café “Übersee”")
  }

  /// A page of nothing but what begins a character, an escape or a tag, as long as the loader lets it be.
  @Test(arguments: [[0xFF], [0x82], [0x8F], [0x8E, 0xFF], [0x1B], [0x1B, 0x24, 0x42], [0x3C, 0xA4]] as [[UInt8]])
  func aHostilePageHasNoCard(unit: [UInt8]) async {
    let page = (0..<LinkPreviewLoader.maximumSize).lazy.map { unit[$0 % unit.count] }
    #expect(await Self.card(page, header: String(repeating: "x", count: 100_000)) == nil)
  }
}
