import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

/// "Show people as planets" (docs/spec.md, "Display").
struct PeopleMaskTests {
  private let alice = TestSigner(label: "mask-alice")
  private let bob = TestSigner(label: "mask-bob")
  private let me = TestSigner(label: "mask-me")

  private var masked: Petnames {
    var names = Petnames()
    names.give("Uncle Bob", to: bob.publicKey)
    names.mask = PeopleMask(besides: [me.publicKey])
    return names
  }

  private func profile(of signer: TestSigner, _ name: String) -> Event {
    signer.sign(
      createdAt: 1, kind: 0, tags: [["emoji", "boat", "https://img.example.com/boat.png"]],
      content: """
        {"name":"\(name)_handle","display_name":"\(name) :boat:","nip05":"\(name)@example.com",\
        "picture":"https://img.example.com/\(name).png","banner":"https://img.example.com/wide.png"}
        """)
  }

  /// Everywhere a row names somebody, and nothing in it gives them away: not their address, their `@name`, nor a picture
  /// that is asked for. The own account stays who it is. Taken off, all is as it was.
  @Test func everybodyInARowIsAPlanetUntilTheMaskGoes() throws {
    let text = "thanks \(try NostrURI.uri(for: .npub(bob.publicKey)))"
    let written = bob.sign(createdAt: 5, kind: 1, content: "hello")
    let rows = [
      bob.sign(createdAt: 11, kind: 1, content: "again"), alice.sign(createdAt: 10, kind: 1, content: text),
      alice.sign(createdAt: 13, kind: 1, tags: [["q", written.id.hex]], content: "quoting"),
      alice.sign(createdAt: 14, kind: 1, tags: [["e", written.id.hex, "", "root"]], content: "an answer"),
      alice.sign(createdAt: 15, kind: 6, tags: [["e", written.id.hex], ["p", bob.publicKey.hex]], content: ""),
      me.sign(createdAt: 16, kind: 1, content: text),
    ]
    var home = HomeMaterializer(authors: nil)
    _ = home.start(
      rows, context: [written, profile(of: bob, "bob"), profile(of: me, "me"), profile(of: alice, "alice")], cut: false)
    func posts() throws -> [HomePost] { try rows.map { try #require(home.post($0.id)) } }
    func bobs(_ posts: [HomePost]) -> [HomeProfile?] {
      [
        posts[0].profile, posts[2].card?.note?.profile, posts[2].card?.post?.profile, posts[3].answered?.profile,
        posts[4].repostedPost?.profile,
      ]
    }
    let before = try posts()
    #expect(bobs(before).allSatisfy { $0?.name == "bob :boat:" })

    let planet = PlanetName.of(bob.publicKey)
    let changed = home.name(masked)
    #expect(Set(changed) == Set(rows.map(\.id)))
    let after = try posts()
    for profile in bobs(after) {
      let profile = try #require(profile)
      #expect(profile.name == planet && profile.isMasked && profile.handle == nil && profile.emoji.isEmpty)
      #expect(profile.picture == nil && profile.banner == nil && profile.nip05 == nil)
      #expect(profile.unmasked.name == "Uncle Bob" && profile.publicName == "bob :boat:")
    }
    #expect(after[1].mentionNames == [bob.publicKey: planet] && after[5].mentionNames == after[1].mentionNames)
    #expect(after[5].profile?.name == "me :boat:")
    #expect(after[0].resolveJobs(ready: { _, _ in false }, loadable: { _ in true }).isEmpty)
    // Another name can wrap the text anew: the list has to hear of it.
    #expect(before[1].rowLayout(loadable: { _ in true }) != after[1].rowLayout(loadable: { _ in true }))

    // A post that comes now, by somebody nothing is stored of.
    let stranger = TestSigner(label: "mask-stranger")
    let late = stranger.sign(createdAt: 20, kind: 1, content: "who am I")
    _ = home.ingest([late])
    #expect(home.post(late.id)?.profile?.name == PlanetName.of(stranger.publicKey))

    _ = home.name(.none)
    let now = try posts()
    #expect(bobs(now) == bobs(before) && home.post(late.id)?.profile == nil)
    #expect(now.map(\.mentionNames) == before.map(\.mentionNames) && now.map(\.card) == before.map(\.card))
  }

  /// Zaps are about money: who sent one is never masked.
  @Test func whoSentAZapIsNotMasked() throws {
    var home = HomeMaterializer(authors: nil, activityAccount: me.publicKey)
    _ = home.start([], context: [profile(of: bob, "bob")], cut: false)
    _ = home.ingest([profile(of: bob, "bob")])
    _ = home.name(masked)
    func name(_ activity: HomeActivity) throws -> String? {
      let id = bob.sign(createdAt: 3, kind: 7, content: "+").id
      let post = HomePost(id: id, author: bob.publicKey, createdAt: 3, text: "", body: .activity(activity))
      return home.withKnownProfiles(post).profile?.name
    }
    #expect(try name(.zap(satoshis: 21, comment: nil)) == "Uncle Bob")
    #expect(try name(.repost) == PlanetName.of(bob.publicKey))
  }

  /// A quote card in a row that is read below its top waits with what would move the words under it. A mask does not: the
  /// user asked for it, and a name must not stay.
  @Test func aQuoteThatWaitsIsMaskedAtOnce() throws {
    let written = bob.sign(createdAt: 5, kind: 1, content: "hello")
    let address = try NostrURI.uri(for: .note(written.id))
    let quoting = alice.sign(createdAt: 9, kind: 1, content: "before \(address) and after")
    var home = HomeMaterializer(authors: nil)
    _ = home.start([quoting], context: [written, profile(of: bob, "bob")], cut: false)
    let shown = try #require(home.post(quoting.id))
    #expect(shown.quoteStandsInText && shown.card?.post?.profile?.name == "bob :boat:")
    _ = home.name(masked)
    let drawn = try #require(home.post(quoting.id)).keepingQuote(of: shown)
    #expect(drawn.card?.post?.profile?.name == PlanetName.of(bob.publicKey))
  }

  /// A profile's own page says who they are (`PetnamesModel.follow(_:knowing:)`), and masks whom the biography names.
  @Test func aBiographyNamesPlanets() throws {
    var header = ProfileHeader(author: alice.publicKey)
    let about = "with \(try NostrURI.uri(for: .npub(bob.publicKey)))"
    _ = header.ingest([
      alice.sign(createdAt: 1, kind: 0, content: #"{"name":"alice","about":"\#(about)"}"#), profile(of: bob, "bob"),
    ])
    var names = masked
    names.mask?.besides.insert(alice.publicKey)
    let changed = header.name(names)
    #expect(
      changed && header.profile?.name == "alice" && header.bio.names == [bob.publicKey: PlanetName.of(bob.publicKey)])
  }

  /// The name is the key's for good: no later version may give somebody another one.
  @Test(arguments: [
    (String(repeating: "0", count: 63) + "1", "Argonis-1b"), (String(repeating: "f", count: 64), "Zephyron-502g"),
    (String(repeating: "0123456789abcdef", count: 4), "Pyralon-815f"),
    (String(repeating: "1", count: 64), "Emberon-234d"),
  ])
  func aKeyHasOneNameForGood(key: String, name: String) throws {
    #expect(PlanetName.of(try #require(PublicKey(hex: key))) == name)
  }
}
