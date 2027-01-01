import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

/// The names the user gives people (docs/spec.md, "Profile").
struct PetnamesTests {
  private let alice = TestSigner(label: "petnames-alice")
  private let bob = TestSigner(label: "petnames-bob")

  private func petnames(_ name: String, for person: PublicKey) -> Petnames {
    var petnames = Petnames()
    petnames.give(name, to: person)
    return petnames
  }

  /// It shows at once wherever they do, in a text that names them too, and what they call themselves stays beside it.
  /// Taken away, the public name is back with its emoji.
  @Test func aNameOfOnesOwnShowsInTheRowsUntilItIsTakenAway() throws {
    let text = "thanks \(try NostrURI.uri(for: .npub(bob.publicKey)))"
    let written = bob.sign(createdAt: 5, kind: 1, content: "hello")
    let rows = [
      alice.sign(createdAt: 10, kind: 1, content: text), bob.sign(createdAt: 11, kind: 1, content: "again"),
      alice.sign(createdAt: 13, kind: 1, tags: [["q", written.id.hex]], content: "quoting"),
      alice.sign(createdAt: 14, kind: 1, tags: [["e", written.id.hex, "", "root"]], content: "an answer"),
    ]
    let profile = bob.sign(
      createdAt: 1, kind: 0, tags: [["emoji", "boat", "https://img.example.com/boat.png"]],
      content: #"{"name":"robert","display_name":"Bob :boat:"}"#)
    var home = HomeMaterializer(authors: nil)
    _ = home.start(rows, context: [written, profile], cut: false)
    func shown() throws -> [HomeProfile?] {
      let posts = try rows.map { try #require(home.post($0.id)) }
      guard case .note(let quoted)? = posts[2].card?.state else { return [] }
      return [posts[1].profile, quoted.profile, posts[3].answered?.profile]
    }
    let (before, text0) = (try shown(), home.post(rows[0].id))
    #expect(before.map { $0?.name } == Array(repeating: "Bob :boat:", count: 3))

    let changed = home.name(petnames("Uncle Bob", for: bob.publicKey))
    #expect(Set(changed) == Set(rows.map(\.id)))
    for profile in try shown() {
      #expect(profile?.name == "Uncle Bob" && profile?.handle == "robert" && profile?.emoji.isEmpty == true)
      #expect(profile?.publicName == "Bob :boat:")
    }
    #expect(home.post(rows[0].id)?.mentionNames == [bob.publicKey: "Uncle Bob"])
    // Another name can wrap the text anew: the list has to hear of it.
    let layouts = [text0, home.post(rows[0].id)].map { $0?.rowLayout(loadable: { _ in true }) }
    #expect(layouts[0] != layouts[1])

    _ = home.name(.none)
    #expect(try shown() == before && home.post(rows[0].id)?.mentionNames == text0?.mentionNames)
    #expect(before.first??.emoji == ["boat": "https://img.example.com/boat.png"])
  }

  /// A name is no profile: the picture and what the person calls themselves are still asked for.
  @Test func somebodyWithANameAloneIsStillLookedUp() throws {
    let post = bob.sign(createdAt: 11, kind: 1, content: "hello")
    var home = HomeMaterializer(authors: nil)
    _ = home.name(petnames("Uncle Bob", for: bob.publicKey))
    _ = home.start([post], cut: false)
    #expect(home.post(post.id)?.profile?.name == "Uncle Bob")
    let jobs = home.post(post.id)?.resolveJobs(ready: { _, _ in false }, loadable: { _ in true })
    #expect(jobs?.contains(.profile(bob.publicKey)) == true)
    var header = ProfileHeader(author: bob.publicKey)
    _ = header.name(petnames("Uncle Bob", for: bob.publicKey))
    #expect(header.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).contains(.profile(bob.publicKey)))
    _ = home.ingest([bob.sign(createdAt: 1, kind: 0, content: #"{"name":"robert"}"#)])
    #expect(home.post(post.id)?.profile?.handle == "robert")
  }

  @Test func aNameIsOneShortLineAndIsKeptAsItIs() throws {
    var petnames = petnames("  Uncle\n Bob ", for: bob.publicKey)
    petnames.give(String(repeating: "a", count: 1_000), to: alice.publicKey)
    #expect(petnames[bob.publicKey] == "Uncle Bob")
    #expect((petnames[alice.publicKey]?.count ?? 0) <= Petnames.longest + 1)
    #expect(try Petnames(stored: petnames.storedForm()) == petnames)
    petnames.give(" \n", to: bob.publicKey)
    #expect(petnames.people == [alice.publicKey])
  }

  /// What another app wrote into the follow list is only offered.
  @Test func theFollowListOffersItsName() {
    let list = alice.sign(
      createdAt: 1, kind: 3,
      tags: [["p", alice.publicKey.hex], ["p", bob.publicKey.hex, "wss://relay.example.com", " Bobby "]], content: "")
    #expect(Petnames.offered(for: bob.publicKey, in: list) == "Bobby")
    #expect(
      Petnames.offered(for: alice.publicKey, in: list) == nil && Petnames.offered(for: bob.publicKey, in: nil) == nil)
  }
}
