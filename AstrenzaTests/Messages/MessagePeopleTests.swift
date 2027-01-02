import Compose
import NostrKit
import NostrTestSupport
import Testing

@testable import Astrenza

/// What a conversation is called (docs/spec.md, "Direct messages").
@MainActor @Suite(.hangCap)
struct MessagePeopleTests {
  /// Anybody in a group can name it. A name cannot turn the text around, and one nobody can see is none.
  @Test func aGroupsNameCannotTurnTheTextOrBeInvisible() throws {
    let world = try MessagesHarness()
    let people = world.model.people
    let group = Conversation([world.alice.publicKey, world.bob.publicKey], without: world.me.publicKey)
    let names = people.title(of: group, named: nil)
    #expect(people.title(of: group, named: "Lunch \u{1F469}\u{200D}\u{1F373}") == "Lunch \u{1F469}\u{200D}\u{1F373}")
    #expect(people.title(of: group, named: "Lunch \u{202E}yadot") == "Lunch \u{FFFD}yadot")
    for name in ["\u{200B}", "\u{2060} \u{3164}", "\u{202E}"] { #expect(people.title(of: group, named: name) == names) }
  }

  /// Each row of a long list asks for its own picture as it comes up, and no row asks for those of the others again.
  @Test func aPictureThatDidNotComeIsNotAskedForByEveryRow() async throws {
    let world = try MessagesHarness()
    let sites = PictureSites()
    let people = MessagePeople(session: world.session, images: sites.cache())
    let shown = (0..<12).map { TestSigner(label: "message-people-\($0)") }
    let addresses = shown.indices.map {
      $0.isMultiple(of: 2) ? "https://media.example.com/\($0).png" : "https://gone.example.com/\($0).png"
    }
    try world.keep(zip(shown, addresses).map(profile))
    for (person, address) in zip(shown, addresses) {
      people.show([person.publicKey])
      await eventually { sites.asked[address] != nil && people.pictures.loading.isEmpty }
    }
    #expect(sites.asked == Dictionary(uniqueKeysWithValues: addresses.map { ($0, 1) }))
  }

  /// The model lives as long as the account's tabs, and somebody can follow thousands.
  @Test func aLongListKeepsThePicturesShownLast() async throws {
    let world = try MessagesHarness()
    let people = MessagePeople(session: world.session, images: PictureSites().cache())
    let shown = (0..<130).map { TestSigner(label: "message-people-\($0)") }
    let addresses = shown.indices.map { "https://media.example.com/\($0).png" }
    try world.keep(zip(shown, addresses).map(profile))
    people.show([shown[0].publicKey])
    await eventually { people.pictures.ready == 1 }
    people.show(shown.dropFirst().map(\.publicKey))
    await eventually { people.pictures.ready == shown.count }
    #expect(people.pictures.loaded.count == 100 && people.pictures.loaded[addresses[0]] == nil)
    // Its row comes up again.
    people.show([shown[0].publicKey])
    await eventually { people.pictures.loading.isEmpty }
    #expect(people.pictures.loaded[addresses[0]] != nil)
  }

  /// Anybody can name anybody in a message, with a picture on a server of their own, which would learn who reads it and
  /// when. Nor is it loaded when the person is asked for again, once there are relays. The one the conversation is with
  /// gets theirs.
  @Test func whoIsOnlyNamedHasNoPictureLoadedWhenTheRelaysAreAskedAgain() async throws {
    let world = try MessagesHarness()
    let (sites, sync) = (PictureSites(), FakeSync())
    let people = MessagePeople(session: world.session, images: sites.cache())
    let (writer, named) = (world.alice, world.bob)
    people.look(with: sync)
    people.show([writer.publicKey])
    people.show([named.publicKey], onlyNames: true)
    await eventually { await sync.profileLookups.asked.joined().count == 2 }
    try world.keep([
      profile(of: writer, with: "https://media.example.com/writer.png"),
      profile(of: named, with: "https://media.example.com/named.png"),
    ])
    people.look(with: sync)
    await eventually {
      people.profile(of: named.publicKey) != nil && people.pictures.ready > 0 && people.pictures.loading.isEmpty
    }
    #expect(sites.asked == ["https://media.example.com/writer.png": 1])
  }

  /// An account without a key has no messages, but it has lists of people too: whom nothing is stored of is looked up, and
  /// a profile that comes later shows.
  @Test func anAccountThatOnlyReadsGetsTheNamesOfPeople() async throws {
    let world = try MessagesHarness(hasKey: false)
    let (people, alice, bob) = (world.model.people, world.alice.publicKey, world.bob.publicKey)
    let sync = try await world.launch()
    let run = Task { await world.model.run() }
    defer { run.cancel() }
    people.show([alice])
    await eventually { await sync.profileLookups.asked.joined().contains(alice) }
    // Shown once the relays are known, and found by another look.
    people.show([bob])
    await eventually { await sync.profileLookups.asked.joined().contains(bob) }
    await sync.store([world.bob.sign(createdAt: 1_700_000_000, kind: 0, content: #"{"name":"Bob"}"#)])
    await eventually { people.name(of: bob) == "Bob" }
    #expect(!world.session.writer.canWrite && world.model.box == nil)
    #expect(await !sync.queries.contains { [4, 1059].contains($0.spec.kinds.first) })
  }

  private func profile(of person: TestSigner, with picture: String) -> Event {
    person.sign(createdAt: 1_700_000_000, kind: 0, tags: [], content: #"{"picture":"\#(picture)"}"#)
  }
}
