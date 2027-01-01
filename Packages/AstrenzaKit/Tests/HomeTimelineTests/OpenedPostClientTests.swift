import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// The app an opened post was written with, as its `client` tag says (docs/spec.md, "Post detail").
struct OpenedPostClientTests {
  private let alice = TestSigner(label: "client-alice")

  private func client(_ tags: [NostrKit.Tag]) -> String? {
    HomePost.opened(alice.sign(createdAt: 100, kind: 1, tags: tags, content: "a post")).first?.client
  }

  @Test func anOpenedPostNamesTheAppItWasWrittenWith() throws {
    let tag: NostrKit.Tag = ["client", "Example", "31990:\(alice.publicKey.hex):example", "wss://relay.example.com"]
    #expect(client([tag]) == "Example")
    #expect(client([]) == nil && client([["client"]]) == nil && client([["client", " \n"]]) == nil)
    let post = alice.sign(createdAt: 100, kind: 1, tags: [tag], content: "a post")
    #expect(HomePost(event: post)?.client == nil, "no row of a list says it")
  }

  /// Anybody writes anything there: it stays one short line and turns nothing around it.
  @Test func aNameThatIsNoneIsCutAndCleaned() {
    #expect(client([["client", "Ex\u{202E}am\u{0}ple\n\n  App"]]) == "Example App")
    #expect(client([["client", String(repeating: "a", count: 100_000)]])?.count == 40)
  }
}
