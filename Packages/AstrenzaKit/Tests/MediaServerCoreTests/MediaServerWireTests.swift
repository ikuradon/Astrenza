import AstrenzaCore
import Foundation
import NostrTestSupport
import Testing

@testable import MediaServerCore

/// What the server is asked, and what its answers mean.
struct MediaServerWireTests {
  @Test func anAddressIsReadAsItIsTypedAndNeverALocalOne() {
    for text in ["media.example.com", " https://Media.Example.com/ ", "https://media.example.com:443/some/path"] {
      #expect(MediaServerAddress(text)?.name == "media.example.com", "\(text)")
    }
    let withPort = MediaServerAddress("media.example.com:8443")
    // The sign-in names the host alone.
    #expect(withPort?.name == "media.example.com:8443" && withPort?.host == "media.example.com")
    for text in ["", "http://media.example.com", "192.168.1.2", "nas.local", "localhost", "a b"] {
      #expect(MediaServerAddress(text) == nil, "\(text)")
    }
  }

  @Test func theAddressOfAPictureTravelsEscaped() throws {
    let server = try #require(MediaServerAddress("media.example.com:8443"))
    let picture = MediaServerPicture(
      address: "https://pics.example/a+b.jpg?w=1&h=%20#x", fit: .cover, side: 240, strength: .strong)
    let request = MediaServerRequest.picture(try #require(picture), server, signedBy: ["Authorization": "x"])
    #expect(
      request?.url.absoluteString
        == "https://media.example.com:8443/v1/picture"
        + "?url=https%3A%2F%2Fpics.example%2Fa%2Bb.jpg%3Fw%3D1%26h%3D%2520%23x&fit=cover&size=240&q=45")
    #expect(request?.headers == ["Authorization": "x", "Accept": "image/webp"])
    // What the server never fetches is not asked for.
    for address in ["https://pics.example:8443/a.jpg", "https://pics.example/" + String(repeating: "a", count: 2_048)] {
      #expect(MediaServerPicture(address: address, fit: .inside, side: 880, strength: .light) == nil)
    }
  }

  @Test(
    arguments: [
      "200": .fine, "400 bad_request": .wrongRequest, "404 not_found": .wrongRequest, "401 pass": .passEnded,
      "401 sign_in": .refused(.signIn), "401 name": .refused(.name), "403 not_allowed": .refused(.notAllowed),
      "422 gone": .noPicture, "503 busy": .trouble(.busy), "503 not_set_up": .trouble(.notSetUp),
      // Of somebody in front of the server, or of no picture server at all.
      "400": .trouble(.other), "401": .trouble(.other), "403": .trouble(.other), "404": .trouble(.other),
      "502": .trouble(.other),
    ] as [String: MediaServerReply])
  func anAnswerIsReadByItsStatusAndItsWord(_ answer: String, _ reply: MediaServerReply) throws {
    let parts = answer.split(separator: " ").map(String.init)
    let headers = parts.count == 2 ? ["x-reason": parts[1]] : [:]
    #expect(MediaServerReply(status: try #require(Int(parts[0])), headers: headers) == reply)
  }

  @Test func howLongALimitLastsIsBelievedWithinAnHour() {
    for (text, wait) in [(nil, 60), ("5", 60), ("600", 600), ("86400", 3_600), ("-1", 60)] as [(String?, Int64)] {
      let reply = MediaServerReply(status: 429, headers: text.map { ["retry-after": $0] } ?? [:])
      #expect(reply == .limited(.seconds(wait)))
    }
  }

  @Test func aCopyWithoutTheOriginalsSizeIsNone() {
    let bytes = Data([1])
    let copy = MediaServerCopy(bytes: bytes, headers: ["picture-size": "4032x3024", "picture-bytes": "3120442"])
    #expect(copy?.width == 4_032 && copy?.height == 3_024 && copy?.originalBytes == 3_120_442)
    for size in ["", "4032", "0x10", "-1x5", "10x20x30", "99999999999999999999x1", "ax b"] {
      #expect(MediaServerCopy(bytes: bytes, headers: ["picture-size": size]) == nil, "\(size)")
    }
  }

  @Test func theStatusSaysWhomTheServerKnowsAndUntilWhen() throws {
    let person = TestSigner(label: "media-account").publicKey
    func status(_ rest: String) -> MediaServerStatus? {
      MediaServerStatus(Data(#"{"person":"\#(person.hex)","phone":"","built":"2027-01-10",\#(rest)}"#.utf8))
    }
    let open = try #require(status(#""version":"1.0.0","allowed":true,"until":null,"can":["picture","facts"]"#))
    #expect(open.person == person && open.isAllowed && open.until == nil && open.version == "1.0.0")
    #expect(status(#""allowed":true,"until":"2027-02-01T00:00:00Z""#)?.until == 1_801_440_000)
    #expect(status(#""allowed":false"#)?.isAllowed == false)
    #expect(status(#""allowed":true,"can":["preview"]"#) == nil)
    #expect(MediaServerStatus(Data("<html>".utf8)) == nil)
  }
}
