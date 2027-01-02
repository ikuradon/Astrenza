import Foundation
import HTTPFetch
import Resolvers
import Synchronization
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Astrenza

/// Copying, saving and sharing a picture (docs/spec.md, "Long press").
@MainActor @Suite(.hangCap)
struct PictureKeeperTests {
  private static let address = "https://media.example.com/folder/night%20walk.jpg?size=small"

  /// A file given to one of iOS' sheets.
  private struct Handed {
    let name: String
    let bytes: Data?
    let use: PictureKeeper.Use
  }

  /// What was asked for and what was kept.
  @MainActor private final class World {
    let asked = Mutex<[String]>([])
    let added = Mutex<[PictureFile]>([])
    var copied: [PictureFile] = []
    var handed: [Handed] = []

    /// Over the app's own cache, whose downloads answer `download`.
    func keeper(mayAdd: Bool = true, _ download: ImageCache.Download) -> PictureKeeper {
      let images = ImageCache(pixelSizes: [:], directory: nil) { [self] url, _ in
        asked.withLock { $0.append(url.absoluteString) }
        return download
      }
      return PictureKeeper(
        PictureKeeper.Parts(
          load: { await images.originalBytes($0) }, store: { await images.store($0, for: $1) },
          mayAddPhotos: { mayAdd },
          add: { [self] file in
            added.withLock { $0.append(file) }
            return true
          },
          copy: { [self] in copied.append($0) },
          hand: { [self] url, use in
            handed.append(Handed(name: url.lastPathComponent, bytes: try? Data(contentsOf: url), use: use))
            return nil
          }))
    }
  }

  /// An iPad ends the app when the sheet does not say where it stands.
  @Test func theShareSheetHasAPlaceOnAnIPad() {
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    let sheet = PictureKeeper.Parts.sheet(for: URL(filePath: "/picture.jpeg"), .share, over: view)
    #expect(sheet.popoverPresentationController?.sourceView === view)
    #expect(sheet.popoverPresentationController?.sourceRect.origin == CGPoint(x: 400, y: 300))
  }

  /// The file of the picture's site goes wherever it is to go as it is, and nobody else is asked for anything.
  @Test func whatIsKeptIsTheSitesOwnFile() async throws {
    let photo = try #require(FixturePictures.photo(2))
    let world = World()
    let keeper = world.keeper(.bytes(photo))
    keeper.take(Self.address, for: .copy)
    #expect(keeper.state == .loading(nil))
    await eventually { keeper.state == .copied }
    keeper.take(Self.address, for: .photos)
    await eventually { keeper.state == .saved }
    for use in [PictureKeeper.Use.files, .share] {
      keeper.take(Self.address, for: use)
      await eventually { world.handed.last?.use == use }
      #expect(keeper.state == nil)
    }
    let added = world.added.withLock { $0 }
    #expect(world.copied.map(\.bytes) == [photo] && added.map(\.bytes) == [photo])
    #expect(added.first?.type == .jpeg && added.first?.fileName == "nightwalk.jpeg")
    #expect(
      world.handed.map(\.bytes) == [photo, photo] && world.handed.map(\.name) == ["nightwalk.jpeg", "nightwalk.jpeg"])
    #expect(world.asked.withLock { Set($0) } == [Self.address])
  }

  @Test(arguments: [
    (ImageCache.Download.tooLarge, OriginalProblem.tooLarge), (.failed, .notLoaded),
    (.bytes(Data("<html>no picture</html>".utf8)), .notLoaded),
  ])
  func whatCannotBeKeptIsSaidUntilItIsClosed(download: ImageCache.Download, problem: OriginalProblem) async {
    let world = World()
    let keeper = world.keeper(download)
    keeper.take(Self.address, for: .photos)
    await eventually { keeper.state == .failed(problem, address: Self.address) }
    #expect(world.added.withLock { $0.isEmpty })
    keeper.close()
    #expect(keeper.state == nil)
  }

  @Test func withoutLeaveToAddToPhotosNothingIsLoaded() async {
    let world = World()
    let keeper = world.keeper(mayAdd: false, .failed)
    keeper.take(Self.address, for: .photos)
    await eventually { keeper.state == .failed(.notAllowed, address: Self.address) }
    #expect(world.asked.withLock { $0.isEmpty })
  }

  /// Anybody writes an address: it names no file outside its folder.
  @Test(arguments: [
    ("https://a.example.com/..%2F..%2Fetc%2Fpasswd", "picture"), ("https://a.example.com/", "picture"),
    ("https://a.example.com/a%3Ab%20c.png", "abc"), ("https://a.example.com/夜の港.jpg", "夜の港"),
  ])
  func aFilesNameHasNothingButLetters(address: String, name: String) throws {
    let photo = try #require(FixturePictures.photo(2))
    let file = try #require(PictureFile(photo, from: address))
    #expect(file.fileName == "\(name).jpeg")
  }
}
