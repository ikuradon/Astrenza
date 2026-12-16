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

  /// User information in any part refuses the URL: a user alone, a password alone, both.
  @Test(arguments: [
    "https://user@img.example.com/a.png", "https://:pw@img.example.com/a.png", "https://user:@img.example.com/a.png",
    "HTTPS://user:pw@img.example.com/a.png",
  ])
  func anyUserInformationIsNotLoadable(text: String) throws {
    #expect(PublicURL.loadable(try Self.url(text)) == nil)
  }

  /// The scheme is HTTPS in any case; any other scheme, none, or HTTPS without a host is refused.
  @Test(arguments: [
    ("hTTpS://img.example.com/a.png", true), ("wss://img.example.com/a.png", false),
    ("file:///img.example.com/a.png", false), ("data:image/png;base64,AAAA", false),
    ("//img.example.com/a.png", false), ("https:img.example.com/a.png", false),
    ("httpss://img.example.com/a.png", false),
  ])
  func onlyTheHTTPSSchemeInAnyCaseWithAHostIsLoadable(text: String, loadable: Bool) throws {
    let url = try Self.url(text)
    #expect(PublicURL.loadable(url) == (loadable ? url : nil))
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
