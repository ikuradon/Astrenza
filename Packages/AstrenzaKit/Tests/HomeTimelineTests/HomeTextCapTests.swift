import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

private let author = TestSigner(label: "cap-author")

private func note(_ content: String, tags: [NostrKit.Tag] = []) -> Event {
  author.sign(createdAt: 2, kind: 1, tags: tags, content: content)
}

/// The caps change a row only past them (decision 0002, "Content parser", "Caps"): the reference implementation has
/// none but the emoji's.
struct HomeTextCapTests {
  @Test func aMediaURLPastTheParsedLengthStaysText() {
    let content = String(repeating: "word ", count: 4_000) + "https://media.example.com/late.jpg"
    let event = note(content)
    #expect(RowFields(reference: event).media.map(\.url) == ["https://media.example.com/late.jpg"])
    let after = RowFields(parsed: event)
    #expect(after.media.isEmpty)
    #expect(after.text == content)
  }

  @Test func mediaPastThePartCapStayText() {
    // Short enough that all of them are within the parsed length.
    let urls = (0..<520).map { "https://example.com/\($0).jpg" }
    let event = note(urls.joined(separator: " "))
    #expect(event.content.utf8.count < 16_384)
    #expect(RowFields(reference: event).media.count == 520)
    let after = RowFields(parsed: event)
    #expect(after.media.map(\.url) == Array(urls.prefix(500)))
    #expect(after.text == urls.dropFirst(500).joined(separator: " "))
  }

  @Test func aURLPastItsCapIsNoLink() {
    let url = "https://example.com/" + String(repeating: "a", count: 3_000)
    let event = note("long " + url)
    #expect(RowFields(reference: event).link == url)
    let after = RowFields(parsed: event)
    #expect(after.link == nil)
    #expect(after.text == "long " + url)
  }

  @Test func anUnbrokenRunPastItsCapIsCut() {
    let event = note(String(repeating: "x", count: 5_000))
    #expect(RowFields(reference: event).text.count == 5_000)
    #expect(RowFields(parsed: event).text == String(repeating: "x", count: 4_096) + "…")
  }

  @Test func aDisplayNamePastItsCapIsCut() {
    let name = String(repeating: "n", count: 300)
    #expect(HomeProfile(name: name, picture: nil).name == String(repeating: "n", count: 256))
    #expect(HomeProfile(name: "short", picture: nil).name == "short")
  }
}
