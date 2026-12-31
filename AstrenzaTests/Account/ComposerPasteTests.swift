import CoreGraphics
import Foundation
import ImageIO
import Pictures
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Astrenza

/// What becomes of the things one can copy (docs/spec.md, "Pictures in a post"), in the text view that is on the screen
/// and from a clipboard of the test's own.
@MainActor @Suite(.hangCap, .serialized)
struct ComposerPasteTests {
  /// "Paste" is offered for each of them, which the text view does by itself for a text alone, and brings pictures in
  /// their order, words into the text, and a sentence for what a post cannot have.
  @Test(arguments: Copied.all)
  func whatWasCopiedGoesWhereItBelongs(_ copied: Copied) async throws {
    let writing = ComposerWritingTests()
    let model = ComposerModel(writer: try await writing.writer(), place: .newPost)
    let board = UIPasteboard.withUniqueName()
    let folder = URL.temporaryDirectory.appending(path: "copied-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let (window, text) = try await writing.show(model, clipboard: board)
    defer {
      window.isHidden = true
      UIPasteboard.remove(withName: board.name)
      try? FileManager.default.removeItem(at: folder)
    }
    try copied.fill(board, folder)
    #expect(text.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
    text.paste(itemProviders: board.itemProviders)
    await eventually {
      model.pictures.items.count == copied.count && model.text == copied.text && model.problem == copied.problem
    }
    let items = model.pictures.items
    if copied.count == copied.numbers.count {
      #expect(try items.map(\.sha256) == copied.numbers.map { try FixturePictures.pick($0).get().sha256 })
    }
    #expect(items.allSatisfy { $0.lost == copied.lost })
    // Nothing comes later.
    try await ComposerWritingTests.rest()
    #expect(model.pictures.items.count == copied.count)
    #expect(model.text == copied.text)
    #expect(model.problem == copied.problem)
  }

  /// A picture of the post that is moved to another place comes over the text, too, and is nothing to paste there.
  @Test func aPictureThatIsMovedIsNoPaste() async throws {
    let writing = ComposerWritingTests()
    let (window, text) = try await writing.show(ComposerModel(writer: try await writing.writer(), place: .newPost))
    defer { window.isHidden = true }
    let (moved, copied) = (NSItemProvider(), NSItemProvider())
    moved.registerDataRepresentation(for: .item, visibility: .all) { _ in nil }
    copied.registerDataRepresentation(for: .png, visibility: .all) { _ in nil }
    #expect(text.canPaste([copied]))
    #expect(!text.canPaste([moved]))
  }

  /// Something one can copy, and what a post gets of it.
  struct Copied: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// Its pictures by their numbers, where they are the fixture's.
    let numbers: [Int]
    let count: Int
    let text: String
    let problem: WriteProblem?
    let lost: PreparedPicture.Loss?
    let fill: @MainActor @Sendable (UIPasteboard, URL) throws -> Void

    init(
      _ name: String, numbers: [Int] = [], count: Int? = nil, text: String = "", problem: WriteProblem? = nil,
      lost: PreparedPicture.Loss? = nil, fill: @escaping @MainActor @Sendable (UIPasteboard, URL) throws -> Void
    ) {
      (testDescription, self.numbers, self.count) = (name, numbers, count ?? numbers.count)
      (self.text, self.problem, self.lost, self.fill) = (text, problem, lost, fill)
    }

    /// Each with the kinds iOS 27.3 has on the clipboard for it.
    static let all = pictures + words + others

    private static let pictures = [
      Copied("two pictures", numbers: [1, 2]) { board, _ in
        board.items = [["public.jpeg": try photo(1)], ["public.jpeg": try photo(2)]]
      },
      Copied("a picture an app made", count: 1) { board, _ in board.image = UIImage(data: try photo(1)) },
      Copied("a picture of a web page", numbers: [1]) { board, _ in
        board.items = [["public.jpeg": try photo(1), "public.url": address]]
      },
      Copied("four picture files", numbers: [1, 2, 3, 4]) { board, folder in
        try copy((1...4).map { try file(photo($0), "\($0).jpg", .jpeg, in: folder) }, to: board)
      },
      Copied("the addresses of two picture files", numbers: [1, 2]) { board, folder in
        board.urls = try (1...2).map { try write(photo($0), "\($0).jpg", in: folder) }
      },
      Copied("a moving picture", count: 1, lost: .movement) { board, _ in
        board.setData(try moving(), forPasteboardType: "com.compuserve.gif")
      },
    ]

    private static let words = [
      Copied("a text", text: "copied words") { board, _ in board.string = "copied words" },
      Copied("a link", text: "https://example.com/a?b=c") { board, _ in
        board.url = URL(string: address)
      },
      Copied("an address", text: "https://example.com/a?b=c") { board, _ in board.items = [["public.url": address]] },
      Copied("a part of a web page", numbers: [1, 2], text: "copied words") { board, _ in
        board.items = [["public.utf8-plain-text": "copied words", "com.apple.flat-rtfd": try page()]]
      },
      Copied("a text and a picture", numbers: [1], text: "copied words") { board, _ in
        board.items = [["public.utf8-plain-text": "copied words"], ["public.jpeg": try photo(1)]]
      },
      Copied("a text and a picture in one", numbers: [1], text: "copied words") { board, _ in
        board.items = [["public.jpeg": try photo(1), "public.utf8-plain-text": "copied words"]]
      },
    ]

    private static let others = [
      Copied("a video and five pictures", numbers: [1, 2, 3, 4], problem: .tooManyPictures) { board, folder in
        let video = try file(Data("video".utf8), "a.mp4", .mpeg4Movie, in: folder)
        try copy([video] + (1...5).map { try file(photo($0), "\($0).jpg", .jpeg, in: folder) }, to: board)
      },
      Copied("a video with its name and a picture of it", problem: .notPasted) { board, folder in
        let video = try file(Data("video".utf8), "a.mp4", .mpeg4Movie, in: folder)
        video.registerObject("a.mp4" as NSString, visibility: .all)
        let picture = try photo(1)
        video.registerDataRepresentation(for: .jpeg, visibility: .all) { done in
          done(picture, nil)
          return nil
        }
        copy([video], to: board)
      },
      Copied("a document", problem: .notPasted) { board, _ in
        board.setData(Data("%PDF-1.4".utf8), forPasteboardType: "com.adobe.pdf")
      },
      Copied("the address of a document", problem: .notPasted) { board, folder in
        board.url = try write(Data("%PDF-1.4".utf8), "a.pdf", in: folder)
      },
      Copied("a folder", problem: .notPasted) { board, folder in
        copy([try file(nil, "folder", .folder, in: folder)], to: board)
      },
      Copied("a picture that is none", problem: .picture(.unreadable)) { board, _ in
        board.setData(Data("no picture".utf8), forPasteboardType: "public.jpeg")
      },
    ]
  }
}

/// What is copied: made up here.
extension ComposerPasteTests.Copied {
  private static let address = "https://example.com/a?b=c"

  private static func photo(_ number: Int) throws -> Data { try #require(FixturePictures.photo(number)) }

  @MainActor private static func copy(_ files: [NSItemProvider], to board: UIPasteboard) {
    board.setItemProviders(files, localOnly: true, expirationDate: nil)
  }

  private static func write(_ content: Data?, _ name: String, in folder: URL) throws -> URL {
    let url = folder.appending(path: name)
    if let content {
      try content.write(to: url)
    } else {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
    return url
  }

  /// As the Files app copies one: a kind of its own first, then the file, and its name. Without content it is a folder.
  private static func file(_ content: Data?, _ name: String, _ type: UTType, in folder: URL) throws -> NSItemProvider {
    let url = try write(content, name, in: folder)
    let provider = NSItemProvider()
    provider.suggestedName = name
    provider.registerDataRepresentation(
      forTypeIdentifier: "com.apple.DocumentManager.FINode.File", visibility: .all
    ) { done in
      done(Data("node".utf8), nil)
      return nil
    }
    provider.registerFileRepresentation(for: type, visibility: .all, openInPlace: true) { done in
      done(url, true, nil)
      return nil
    }
    return provider
  }

  private static func moving() throws -> Data {
    let data = NSMutableData()
    let gif = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))
    for color in [UIColor.red, .blue] { CGImageDestinationAddImage(gif, try #require(square(200, color).cgImage), nil) }
    #expect(CGImageDestinationFinalize(gif))
    return data as Data
  }

  /// Words, a photo, an emoji that is a picture, and another photo.
  private static func page() throws -> Data {
    let page = NSMutableAttributedString(string: "copied words")
    let emoji = try #require(square(72, .red).pngData())
    for (name, picture) in [("a.jpg", try photo(1)), ("emoji.png", emoji), ("b.jpg", try photo(2))] {
      let file = FileWrapper(regularFileWithContents: picture)
      file.preferredFilename = name
      let attachment = NSTextAttachment()
      attachment.fileWrapper = file
      page.append(NSAttributedString(attachment: attachment))
    }
    return try page.data(
      from: NSRange(location: 0, length: page.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
  }

  private static func square(_ side: CGFloat, _ color: UIColor) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image {
      color.setFill()
      $0.fill(CGRect(x: 0, y: 0, width: side, height: side))
    }
  }
}
