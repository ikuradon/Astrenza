import Foundation
import Testing

@testable import SyncCore

/// The URL rule of every load from the network, on the URLs the loader's own tests ask for (`PublicHTTPSLoaderTests`):
/// what they refuse before asking, and the public names the loader then resolves.
struct PublicURLTests {
  static func url(_ text: String) throws -> URL {
    try #require(URL(string: text))
  }

  @Test(arguments: [
    "https://img.example.com/a.png", "https://empty.example.com/a.png", "https://loopback.example.com/a.png",
    "https://mixed.example.com/a.png", "https://mapped.example.com/a.png", "https://metadata.example.com/a.png",
    "https://carrier.example.com/a.png", "https://ula.example.com/a.png", "HTTPS://img.example.com/a.png",
  ])
  func anHTTPSURLWithAPublicNameAndNoUserInformationIsLoadableAsItIs(text: String) throws {
    let url = try Self.url(text)
    #expect(PublicURL.loadable(url) == url)
  }

  @Test(arguments: ["http://img.example.com/a.png", "ftp://img.example.com/a.png", "https://user:pw@img.example.com/a"])
  func onlyHTTPSWithoutUserInformationIsLoadable(text: String) throws {
    #expect(PublicURL.loadable(try Self.url(text)) == nil)
  }

  @Test(arguments: [
    "https://printer.local/a.png", "https://localhost/a.png", "https://127.0.0.1/a.png", "https://[::1]/a.png",
    "https://router.lan/a.png", "https://intranet/a.png", "https://10.0.0.1/a.png", "https://0x7f.1/a.png",
    "https://db.internal/a.png", "https://img%2Eexample.com/a.png",
  ])
  func aHostThatIsNotAPublicNameAsWrittenIsNotLoadable(text: String) throws {
    #expect(PublicURL.loadable(try Self.url(text)) == nil)
  }
}
