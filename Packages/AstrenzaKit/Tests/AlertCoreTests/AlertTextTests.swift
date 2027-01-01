import NostrKit
import NostrTestSupport
import Testing

@testable import AlertCore

private let alice = TestSigner(label: "alerts-alice")

/// What stands under a notification's title: words of a stranger.
struct AlertTextTests {
  private func text(_ content: String, tags: [NostrKit.Tag] = []) -> AlertText? {
    AlertText(alice.sign(createdAt: 1, kind: 1, tags: tags, content: content)) { _ in "Alice" }
  }

  @Test func peopleHaveTheirNames() throws {
    let link = try NostrURI.uri(for: .npub(alice.publicKey))
    #expect(text("Hello \(link),\n\nsee #lamps") == .text("Hello @Alice, see #lamps"))
  }

  /// No character may turn the line around or stand for nothing.
  @Test func whatCannotBeSeenIsGone() {
    #expect(text("pay \u{202E}ecila\u{202C} now\u{0007}\u{2066}!") == .text("pay ecila now!"))
    #expect(text(" \n\u{200B} ") == nil)
  }

  @Test func aLongTextEndsBetweenTwoCharacters() throws {
    let family = "👨‍👩‍👧‍👦"
    #expect(text(String(repeating: family, count: 300)) == .text(String(repeating: family, count: 80) + "…"))
    #expect(text(String(repeating: "灯", count: 201)) == .text(String(repeating: "灯", count: 200) + "…"))
    #expect(text(String(repeating: "灯", count: 200)) == .text(String(repeating: "灯", count: 200)))
  }

  /// The reason, and nothing of what it warns of.
  @Test func aContentWarningHidesTheText() {
    #expect(text("the end of the film", tags: [["content-warning", "Spoiler"]]) == .warning("Spoiler"))
    #expect(text("the end of the film", tags: [["content-warning"]]) == .warning(nil))
  }

  /// Nobody asks a relay for the title.
  @Test func aPostThatIsNothingButAnArticlesAddressSaysSo() throws {
    let address = EventCoordinate(kind: 30_023, pubkey: alice.publicKey, identifier: "a")
    let link = try NostrURI.uri(for: .naddr(AddressPointer(coordinate: address)))
    #expect(text(link) == .article && text("", tags: [["q", address.description]]) == .article)
    #expect(text("read \(link)") == .text("read"))
  }
}
