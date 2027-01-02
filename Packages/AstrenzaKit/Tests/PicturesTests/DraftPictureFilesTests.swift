import Foundation
import NostrKit
import Store
import Testing

@testable import Pictures

/// The pictures of a draft on the disk (docs/spec.md, W7).
struct DraftPictureFilesTests {
  private let directory = URL.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
  private let answered: DraftPlace

  init() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    answered = .reply(to: try #require(EventID(hex: String(repeating: "7", count: 64))))
  }

  private func picture(_ shade: UInt8) throws -> PreparedPicture {
    // A picture of one pixel: a header and its colour.
    try PreparedPicture(redrawing: Data("P6 1 1 255 ".utf8 + [shade, shade, shade]))
  }

  @Test func picturesStayWithTheirDraftUntilItIsGone() throws {
    let (one, two) = (try picture(10), try picture(200))
    let files = DraftPictureFiles(directory: directory)
    var pictures = [one, two].map { DraftPicture($0) }
    pictures[1].alt = "A grey square"
    let server = try #require(PictureServer("pictures.example.com"))
    pictures[0].setUploaded(at: "https://cdn.example.com/1.jpg", on: server)
    for picture in [one, two] { try files.write(picture, at: .newPost) }
    try files.save(pictures, at: .newPost)
    try files.write(one, at: answered)
    try files.save([pictures[0]], at: answered)

    // As the next launch finds them.
    let later = DraftPictureFiles(directory: directory)
    #expect(later.pictures(at: .newPost) == pictures && later.pictures(at: answered) == [pictures[0]])
    #expect(later.pictures(at: .newPost).first?.address(on: server) == "https://cdn.example.com/1.jpg")
    #expect(try later.file(of: pictures[1], at: .newPost) == two.file)
    #expect(Set(later.places()) == [.newPost, answered])
    later.removeAll(at: .newPost)
    #expect(later.places() == [answered] && later.pictures(at: .newPost).isEmpty)
    #expect(try later.file(of: pictures[0], at: answered) == one.file)
    try later.save([], at: answered)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).isEmpty)
  }

  /// A new post is put aside for another one, with the pictures of each post of its thread.
  @Test func picturesGoWithADraftThatIsPutAside() throws {
    let files = DraftPictureFiles(directory: directory)
    let picture = try picture(10)
    let pictures = [DraftPicture(picture), DraftPicture(picture, post: "second")]
    #expect(Set(pictures.map(\.id)).count == 2)
    try files.write(picture, at: .newPost)
    try files.save(pictures, at: .newPost)
    let list = directory.appending(path: "new/pictures.json").path(percentEncoded: false)
    let second = Date(timeIntervalSince1970: 1_000)
    try FileManager.default.setAttributes([.modificationDate: second], ofItemAtPath: list)
    let aside = DraftPlace.another(UUID())
    try files.move(from: .newPost, to: aside)
    try files.move(from: .newPost, to: .another(UUID()))
    #expect(files.places() == [aside] && files.pictures(at: aside) == pictures)
    // It was written when it was before.
    #expect(files.savedAt(aside) == 1_000 && files.savedAt(.newPost) == nil)
    #expect(files.pictures(at: aside).map(\.post) == ["", "second"])
    #expect(try files.file(of: pictures[1], at: aside) == picture.file)
  }

  /// The app before this one kept a list without blurhashes.
  @Test func aDraftFromBeforeStillOpens() throws {
    let files = DraftPictureFiles(directory: directory)
    let (picture, server) = (try picture(10), try #require(PictureServer("pictures.example.com")))
    try files.write(picture, at: .newPost)
    let list = directory.appending(path: "new").appending(path: "pictures.json")
    try Data(
      #"""
      [{"sha256":"\#(picture.sha256)","mediaType":"image/jpeg","width":1,"height":1,"alt":"A grey square",
      "upload":{"server":"\#(server.name)","url":"https://cdn.example.com/1.jpg"}}]
      """#.utf8
    ).write(to: list)
    let opened = try #require(files.pictures(at: .newPost).first)
    #expect(opened.alt == "A grey square" && opened.address(on: server) == "https://cdn.example.com/1.jpg")
    #expect(opened.uploaded(at: "https://cdn.example.com/1.jpg").blurhash == nil)
  }

  /// The app ended after a file was written and before the draft had it.
  @Test func aFileNoDraftHasIsDeleted() throws {
    let files = DraftPictureFiles(directory: directory)
    let (kept, stray) = (try picture(10), try picture(200))
    for picture in [kept, stray] { try files.write(picture, at: .newPost) }
    try files.save([DraftPicture(kept)], at: .newPost)
    files.removeStrays(at: .newPost)
    #expect(files.pictures(at: .newPost).map(\.sha256) == [kept.sha256])
    #expect(throws: (any Error).self) { try files.file(of: DraftPicture(stray), at: .newPost) }
  }

  /// A picture that is still being prepared when its account is removed must not come back to the disk.
  @Test func nothingIsWrittenOnceTheAccountIsGone() throws {
    let files = DraftPictureFiles(directory: directory)
    let late = try picture(10)
    try FileManager.default.removeItem(at: directory)
    #expect(throws: (any Error).self) { try files.write(late, at: .newPost) }
    #expect(throws: (any Error).self) { try files.save([DraftPicture(late)], at: .newPost) }
    #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
  }
}
