import Compose
import Foundation
import HTTPFetch
import NostrCrypto
import NostrKit
import NostrTestSupport
import Synchronization
import Testing

@testable import Pictures

/// An upload to a Blossom server and its answer, which nobody vouches for. No network: `send` is the test's.
struct PictureUploaderTests {
  private static let me = TestSigner(label: "pictures-me")
  private static let hash = String(repeating: "ab", count: 32)
  private static let other = String(repeating: "cd", count: 32)

  @Test func theFileGoesToTheServersUploadAddressWithTheSignedWordForIt() async throws {
    let server = try #require(PictureServer("https://Pictures.example.com:8443/some/path"))
    let picture = try JSONDecoder().decode(
      DraftPicture.self,
      from: Data(#"{"sha256":"\#(Self.hash)","mediaType":"image/png","width":3,"height":2,"alt":""}"#.utf8))
    let sent = Mutex<(HTTPSUpload, URL)?>(nil)
    let uploader = PictureUploader { upload, url in
      sent.withLock { $0 = (upload, url) }
      let answer = #"{"url":"https://cdn.example.com/\#(Self.hash).png","sha256":"\#(Self.hash)","size":6,"type":"x"}"#
      return HTTPSResource(body: Data(answer.utf8), mediaType: nil)
    }
    let draft = EventDraft.uploadAuthorization(sha256: Self.hash, host: server.host, now: 1_700_000_000)
    let word = Self.me.sign(createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: draft.content)
    let address = try await uploader.upload(Data("a file".utf8), of: picture, to: server, authorization: word)
    #expect(address == "https://cdn.example.com/\(Self.hash).png")
    let (upload, url) = try #require(sent.withLock { $0 })
    #expect(url.absoluteString == "https://pictures.example.com:8443/upload")
    #expect(upload.body == Data("a file".utf8) && upload.mediaType == "image/png")
    #expect(upload.headers["X-SHA-256"] == Self.hash)
    let header = try #require(upload.headers["Authorization"])
    #expect(header.hasPrefix("Nostr ") && !header.contains("="))
    let encoded = String(header.dropFirst(6)).replacing("-", with: "+").replacing("_", with: "/")
    let json = try #require(Data(base64Encoded: encoded))
    #expect(try JSONDecoder().decode([String: AnyValue].self, from: json)["id"]?.text == word.id.hex)
  }

  private struct AnyValue: Decodable {
    let text: String?
    init(from decoder: any Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
  }

  /// The address goes into a post: nothing that leads elsewhere, to another file or into the text around it.
  @Test(arguments: [
    #"{"url":"https://cdn.example.com/HASH.jpg","sha256":"OTHER"}"#,
    #"{"url":"https://cdn.example.com/OTHER.jpg"}"#,
    #"{"url":"https://cdn.example.com/HASH/OTHER.jpg","sha256":"HASH"}"#,
    #"{"url":"http://cdn.example.com/HASH.jpg"}"#, #"{"url":"https://192.168.1.20/HASH.jpg"}"#,
    #"{"url":"https://cdn.local/HASH.jpg"}"#, #"{"url":"https://user:pw@cdn.example.com/HASH.jpg"}"#,
    #"{"url":"https://cdn.example.com/HASH.jpg and more"}"#, #"{"url":"https://cdn.example.com/HASH.jpg\nnostr:x"}"#,
    #"{"url":"https://cdn.example.com/HASH.jpg,"}"#, #"{"url":"/HASH.jpg"}"#, #"{"message":"ok"}"#, "ok", "",
  ])
  func anAnswerThatIsNotTheFilesAddressIsRefused(_ answer: String) {
    let answer = answer.replacing("HASH", with: Self.hash).replacing("OTHER", with: Self.other)
    #expect(PictureUploader.address(in: Data(answer.utf8), of: Self.hash) == nil)
  }

  @Test func anAddressMayNameTheFileOrNot() {
    for url in ["https://cdn.example.com/\(Self.other)/\(Self.hash).webp", "https://cdn.example.com/i/kitten.jpg"] {
      #expect(PictureUploader.address(in: Data(#"{"url":"\#(url)"}"#.utf8), of: Self.hash) == url)
    }
  }

  @Test func aServerIsAPublicHTTPSHost() {
    for text in [" pictures.example.com ", "https://PICTURES.example.com/", "https://pictures.example.com:443/upload"] {
      #expect(PictureServer(text)?.name == "pictures.example.com", "\(text)")
    }
    #expect(PictureServer("pictures.example.com:8443")?.name == "pictures.example.com:8443")
    for text in [
      "", "http://pictures.example.com", "localhost", "10.0.0.1", "a b.example.com", "me@pictures.example.com",
    ] {
      #expect(PictureServer(text) == nil, "\(text)")
    }
  }

  @Test func theAccountsListNamesTheFirstServerThatCanBeAsked() {
    let tags: [NostrKit.Tag] = [
      ["server", "http://old.example.com"], ["server"], ["server", "https://first.example.com"],
      ["server", "https://second.example.com"],
    ]
    let list = Self.me.sign(createdAt: 1, kind: 10_063, tags: tags, content: "")
    #expect(PictureServer(list: list)?.name == "first.example.com")
    #expect(PictureServer(list: Self.me.sign(createdAt: 1, kind: 10_063, content: "")) == nil)
  }
}
