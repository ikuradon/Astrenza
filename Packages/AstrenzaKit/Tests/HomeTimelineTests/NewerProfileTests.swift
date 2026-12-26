import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

/// A newer profile of somebody whose posts show (docs/spec.md, "A post in a list").
struct NewerProfileTests {
  private let alice = TestSigner(label: "newer-profile-alice")
  private let bob = TestSigner(label: "newer-profile-bob")

  private func profile(_ signer: TestSigner, _ second: Int64, _ name: String, picture: String) -> Event {
    signer.sign(createdAt: second, kind: 0, content: #"{"name":"\#(name)","picture":"\#(picture)"}"#)
  }

  /// It changes what every row says of them and the height of none: a text that names them keeps the name it has, which
  /// the next list shows as it is now.
  @Test func aNewerProfileChangesTheHeightOfNoRow() throws {
    let text = "thanks \(try NostrURI.uri(for: .npub(bob.publicKey)))"
    let written = bob.sign(createdAt: 5, kind: 1, content: text)
    let rows = [
      alice.sign(createdAt: 10, kind: 1, content: text), bob.sign(createdAt: 11, kind: 1, content: "hello"),
      alice.sign(createdAt: 12, kind: 6, tags: [["e", written.id.hex]], content: ""),
      alice.sign(createdAt: 13, kind: 1, tags: [["q", written.id.hex]], content: "quoting"),
      alice.sign(createdAt: 14, kind: 1, tags: [["e", written.id.hex, "", "root"]], content: "an answer"),
    ]
    let before = profile(bob, 1, "Bob", picture: "https://img.example.com/before.png")
    let after = profile(bob, 20, "Robert of the long name", picture: "https://img.example.com/after.png")
    var home = HomeMaterializer(authors: nil)
    _ = home.start(rows, context: [written, before], cut: false)
    let layouts = rows.map { home.post($0.id)?.rowLayout(loadable: { _ in true }) }
    let update = home.ingest([after])
    // The first row only names them.
    #expect(Set(update.resolved) == Set(rows.dropFirst().map(\.id)))
    #expect(rows.map { home.post($0.id)?.rowLayout(loadable: { _ in true }) } == layouts)
    #expect(home.post(rows[0].id)?.mentionNames == [bob.publicKey: "Bob"])
    let shown = try #require(home.post(rows[1].id)?.profile)
    #expect(shown.name == "Robert of the long name")
    #expect(
      shown.formerPicture == "https://img.example.com/before.png", "nothing stands until the new picture is there")
    var next = HomeMaterializer(authors: nil)
    _ = next.start(rows, context: [written, after], cut: false)
    #expect(next.post(rows[0].id)?.mentionNames == [bob.publicKey: "Robert of the long name"])
  }

  /// A change of the text about somebody leaves the picture that is still on its way with the one before it.
  @Test func thePictureBeforeStandsUntilTheNewOneCame() {
    var header = ProfileHeader(author: bob.publicKey)
    for (second, picture) in [(1, "a"), (2, "b"), (3, "b")] as [(Int64, String)] {
      _ = header.ingest([profile(bob, second, "Bob \(second)", picture: "https://img.example.com/\(picture).png")])
    }
    #expect(header.profile?.name == "Bob 3")
    #expect(header.profile?.formerPicture == "https://img.example.com/a.png")
  }
}
