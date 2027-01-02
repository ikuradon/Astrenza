import AstrenzaCore
import Foundation
import NostrTestSupport
import ResolverCore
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
      // Of somebody in front of the server, or of no preview server at all.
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

  /// What follows a `#` never reaches a site, so it does not reach the server either. The page's site learns one language.
  @Test func aLinkTravelsWithoutItsFragment() throws {
    let server = try #require(MediaServerAddress("media.example.com"))
    let page = try #require(MediaServerPage(address: "https://news.example/a?b=1&c=散歩#secret"))
    let request = MediaServerRequest.preview(page, server, languages: ["ja-JP", "en-JP"], signedBy: ["X": "y"])
    #expect(
      request?.url.absoluteString
        == "https://media.example.com/v1/preview?url=https%3A%2F%2Fnews.example%2Fa%3Fb%3D1%26c%3D%E6%95%A3%E6%AD%A9")
    #expect(request?.headers == ["Accept-Language": "ja-JP", "X": "y"])
    #expect(MediaServerPage(address: "https://news.example:8443/a") == nil)
    // A mark that makes one character with the `#`.
    let marked = MediaServerPage(address: "https://news.example/a#\u{FE0F}\u{20E3}secret")
    #expect(marked?.address == "https://news.example/a")
  }

  /// Nothing of an answer is believed that a page itself could not say.
  @Test func anAnswerAboutAPageIsCutAndChecked() throws {
    func said(_ json: String) -> MediaServerPreview? { MediaServerPreview(Data(json.utf8)) }
    func card(_ json: String) -> LinkPreview? {
      if case .card(let card) = said(#"{"status":"ok","card":\#(json)}"#)?.finding { card } else { nil }
    }
    let whole = card(
      #"{"title":" A\n title ","text":"T","site":"S","image":{"url":"https://a.example/i.jpg","width":1200,"height":630}}"#
    )
    #expect(whole?.title == "A title" && whole?.description == "T" && whole?.image == "https://a.example/i.jpg")
    #expect(whole?.imageSize == PictureSize(width: 1_200, height: 630) && whole?.imageBlurhash == nil)
    for (text, isOne) in [("LEHV6nWB2yk8pyo0adR*.7kCMdnj", true), ("no blurhash", false)] {
      let blurred = card(#"{"title":"T","image":{"url":"https://a.example/i.jpg","blurhash":"\#(text)"}}"#)
      #expect((blurred?.imageBlurhash != nil) == isOne && blurred?.image != nil)
    }
    #expect(card(#"{"title":"\#(String(repeating: "a", count: 5_000))"}"#)?.title?.count == 300)
    #expect(whole?.published == nil && card(#"{"title":"T","published":"2026-12-31"}"#)?.published == 1_798_718_400)
    for image in [
      #""http://a.example/i.jpg""#, #""/i.jpg""#, #""https://a.example/\#(String(repeating: "i", count: 2_048))""#,
    ] {
      #expect(card(#"{"title":"T","image":{"url":\#(image)}}"#) == LinkPreview(title: "T", image: nil))
    }
    let sizeless = card(#"{"title":"T","image":{"url":"https://a.example/i.jpg","width":0,"height":99999999}}"#)
    #expect(sizeless?.image != nil && sizeless?.imageSize == nil)

    #expect(said(#"{"status":"none","keep":86400}"#)?.finding == .nothing)
    let failed = try #require(said(#"{"status":"failed","reason":"refused","keep":21600}"#))
    #expect(failed.finding == .notRead && failed.holds == .hours(6))
    // Nobody knows more after these, and none stops the asking for ever.
    for json in [#"{"status":"ok"}"#, #"{"status":"ok","card":{"title":" "}}"#, #"{"status":"later"}"#] {
      #expect(said(json)?.finding == .notRead && said(json)?.holds == .hours(1), "\(json)")
    }
    #expect(said(#"{"status":"failed","keep":-5}"#)?.holds == .seconds(30))
    #expect(said(#"{"status":"failed","keep":999999999}"#)?.holds == .hours(24))
    #expect(said("<html>") == nil && said("{}") == nil)
  }

  /// Fifty at most, and none the server never fetches. What it says of one it was not asked about, or without a size,
  /// is nothing.
  @Test func manyPicturesAreAskedAboutInOneQuestion() throws {
    let server = try #require(MediaServerAddress("media.example.com"))
    let (first, second) = ("https://pics.example/a.jpg?w=1&h=2", "https://pics.example/b.png")
    let pictures = try #require(
      MediaServerPictures(addresses: ["https://pics.example:8443/x.jpg", first, second]))
    let request = try #require(MediaServerRequest.facts(of: pictures, server, signedBy: ["X": "y"]))
    #expect(request.url.absoluteString == "https://media.example.com/v1/facts" && request.headers == ["X": "y"])
    #expect(
      request.body.flatMap { String(bytes: $0, encoding: .utf8) }
        == #"{"pictures":["\#(first)","\#(second)"],"wait_ms":300}"#)
    #expect(MediaServerPictures(addresses: ["https://pics.example:8443/x.jpg"]) == nil)
    let many = MediaServerPictures(addresses: (0..<60).map { "https://pics.example/\($0).jpg" })
    #expect(many?.addresses.count == 50)
    // The server takes 128 KiB, and a question it refuses would end them all for an hour.
    let quoted = (0..<50).map { "https://pics.example/\($0)/" + String(repeating: "\"", count: 2_000) }
    #expect(MediaServerPictures(addresses: quoted + [first])?.question.map { $0.count <= 128 << 10 } == true)

    func said(_ json: String) -> [String: PictureFacts]? { pictures.facts(in: Data(json.utf8)) }
    let (hash, wide) = ("LEHV6nWB2yk8pyo0adR*.7kCMdnj", try #require(PictureSize(width: 4_032, height: 3_024)))
    // As the server writes it: an ampersand is escaped, and a blurhash it could not make is empty.
    let answer =
      #"{"pictures":{"https://pics.example/a.jpg?w=1\u0026h=2":{"width":4032,"height":3024,"blurhash":"\#(hash)"},"#
      + #""\#(second)":{"width":4032,"height":3024,"blurhash":""},"https://pics.example/c":{"width":1,"height":1}}}"#
    #expect(
      said(answer) == [
        first: PictureFacts(size: wide, blurhash: Blurhash(hash)), second: PictureFacts(size: wide),
      ])
    for fact in [#"{"width":0,"height":5}"#, #"{"width":-3,"height":5}"#, #"{"blurhash":"\#(hash)"}"#] {
      #expect(said(#"{"pictures":{"\#(second)":\#(fact)}}"#) == [:], "\(fact)")
    }
    #expect(said("<html>") == nil && said("{}") == nil)
  }

  @Test func theUsageSaysWhatIsLeftAndTheOwnersTotalsOnlyWhenTheyAreThere() throws {
    let counted = #""today":{"sent":38,"fetched":45,"pictures":1,"previews":0,"originals":410},"month":{"sent":-7}"#
    let person = try #require(
      MediaServerUsage(Data(#"{"since":"x",\#(counted),"left":{"sent":500,"fetched":5000},"new":1}"#.utf8)))
    #expect(person.today == .init(sent: 38, originals: 410) && person.month == .init(sent: 0, originals: 0))
    #expect(person.leftToday == 500 && person.total == nil)
    let usedUp = MediaServerUsage(Data(#"{\#(counted),"left":{"sent":500,"fetched":0}}"#.utf8))
    #expect(usedUp?.leftToday == 0)
    let owner = MediaServerUsage(
      Data(#"{\#(counted),"left":null,"server":{\#(counted),"cache":{"bytes":86016,"limit":9},"people":[]}}"#.utf8))
    #expect(owner?.leftToday == nil && owner?.total == .init(sentToday: 38, sentThisMonth: 0, cache: 86_016))
    #expect(MediaServerUsage(Data("<html>".utf8)) == nil)
  }
}
