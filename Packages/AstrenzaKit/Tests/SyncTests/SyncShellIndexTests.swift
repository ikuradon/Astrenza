import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// People whose profile the relays they are read from do not have are looked for on the index relays (decision 0002,
/// "Resolvers"): one question a minute, about fifty people, over one connection.
@Suite(.serialized, .hangCap)
struct SyncShellIndexTests {
  typealias Fix = SyncFixtures

  /// The one that answers in full, and the one that fills its answer with old versions.
  static let full = BootstrapRelays.indexes[1]
  static let sparse = BootstrapRelays.indexes[0]
  static let strangers = (0..<120).map { TestSigner(label: "index-stranger-\($0)") }

  static func profile(_ person: TestSigner, at createdAt: Int64 = Fix.now - 100) -> Event {
    person.sign(createdAt: createdAt, kind: 0, content: #"{"name":"somebody"}"#)
  }

  /// An account that follows author 0, with its home sync running: neither relay of the plan has a profile of anybody.
  static func world(
    full: [Event] = [], sparse: [Event] = [], mode: SyncSettings.Mode = .outbox, socketCap: Int = 24
  ) async throws -> SyncTestBed {
    var settings = Fix.settings
    settings.bootstrapRelays += BootstrapRelays.indexes.map(\.string)
    settings.mode = mode
    settings.limitsRelays = true
    (settings.outboxBudget, settings.mobileDataBudget, settings.socketCap) = (min(20, socketCap), 4, socketCap)
    let list = Fix.relayList(Fix.authors[0], write: [Fix.relayA, Fix.relayB])
    let discovery = Fix.accountEvents(follows: [Fix.authors[0]]) + [list]
    let bed = try SyncTestBed(
      account: Fix.account.publicKey, settings: settings,
      relays: [
        Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own, discovery), Fix.relay(Fix.relayA),
        Fix.relay(Fix.relayB), Fix.relay(Self.full, full), Fix.relay(Self.sparse, sparse),
      ])
    await bed.discoverAndStart()
    return bed
  }

  /// The people each question to `relay` was about, by its order, without those of discovery: it asks for the
  /// account's profile alone, and for the relay list of the one it follows.
  static func questions(to relay: RelayURL, kind: Int = 0, in bed: SyncTestBed) -> [Set<PublicKey>] {
    var relays: [Int: String] = [:]
    var asked: [Set<PublicKey>] = []
    for action in bed.transport.actions {
      if case .open(let connection, let url) = action { relays[connection] = url }
      guard case .send(let connection, let text) = action, relays[connection] == relay.string,
        case .req(_, let filters)? = try? ClientMessage(json: Array(text.utf8)), filters.first?.kinds == [kind],
        let people = filters.first?.authors,
        people != [(kind == 0 ? Fix.account : Fix.authors[0]).publicKey]
      else { continue }
      asked.append(Set(filters.flatMap { $0.authors ?? [] }))
    }
    return asked
  }

  static func connections(to relay: RelayURL, in bed: SyncTestBed) -> Int {
    bed.transport.connections.count { $0.request.url.absoluteString == relay.string }
  }

  static func hasProfile(_ person: TestSigner, in bed: SyncTestBed) throws -> Bool {
    try !bed.store.events(matching: Filter(authors: [person.publicKey], kinds: [0])).isEmpty
  }

  /// Followed or not: the first one's own relay and the account's read relays have nothing of them.
  @Test func aProfileTheirRelaysLackComesFromTheIndexRelay() async throws {
    let people = [Fix.authors[0], Self.strangers[0]]
    let bed = try await Self.world(full: people.map { Self.profile($0) })
    let result = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(people.map(\.publicKey)) }
    #expect(result.found.isEmpty)
    await bed.settle()
    for person in people { #expect(try Self.hasProfile(person, in: bed)) }
    #expect(Self.questions(to: Self.full, in: bed) == [Set(people.map(\.publicKey))])
    #expect(Self.questions(to: Self.sparse, in: bed).isEmpty, "nobody was left to ask the other one about")
  }

  @Test func aHundredAndTwentyPeopleAreThreeQuestionsAMinuteApartOverOneConnection() async throws {
    let bed = try await Self.world(full: Self.strangers.map { Self.profile($0) })
    let before = Self.connections(to: Self.full, in: bed)
    for start in [0, 50, 100] {
      let piece = Self.strangers[start..<min(start + 50, 120)].map(\.publicKey)
      _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(piece, for: .follows) }
    }
    await bed.settle()
    #expect(Self.questions(to: Self.full, in: bed).count == 1)
    await bed.advance(by: .seconds(50))
    #expect(Self.questions(to: Self.full, in: bed).count == 1)
    await bed.advance(by: .minutes(5))
    let questions = Self.questions(to: Self.full, in: bed)
    #expect(questions.map(\.count).sorted() == [20, 50, 50])
    #expect(questions.reduce(into: Set()) { $0.formUnion($1) } == Set(Self.strangers.map(\.publicKey)))
    #expect(Self.connections(to: Self.full, in: bed) == before + 1)
    #expect(await bed.sync.sessions[Self.full] == nil, "the connection closed after the last question")
  }

  /// Fifty old versions of one person fill the answer, which then says that this is all.
  @Test func anAnswerFullOfOldVersionsSaysNothingOfTheOthers() async throws {
    let (known, others) = (Self.strangers[0], Array(Self.strangers[1..<50]))
    let versions = (0..<60).map { Self.profile(known, at: Fix.now - 100 - Int64($0)) }
    let bed = try await Self.world(sparse: versions)
    bed.network.setReachable(Self.full, false)
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(([known] + others).map(\.publicKey)) }
    await bed.settle()
    #expect(try Self.hasProfile(known, in: bed))
    await bed.advance(by: .minutes(2))
    let questions = Self.questions(to: Self.sparse, in: bed)
    #expect(questions.dropFirst().first == Set(others.map(\.publicKey)), "they were not asked about again")
    // That answer was shorter than it could have been: they have none, and are left alone for a day.
    let count = questions.count
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(others.map(\.publicKey)) }
    await bed.advance(by: .hours(1))
    #expect(Self.questions(to: Self.sparse, in: bed).count == count)
  }

  /// It does not wait for the minute, takes those who wait along, and also asks where the person writes.
  @Test func anOpenedProfileIsAskedForAtOnce() async throws {
    let opened = Self.strangers[119]
    let list = Fix.relayList(opened, write: [Fix.relayB])
    let bed = try await Self.world(full: Self.strangers.map { Self.profile($0) } + [list])
    let shown = Self.strangers[0..<100].map(\.publicKey)
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(shown) }
    await bed.settle()
    #expect(Self.questions(to: Self.full, in: bed).count == 1)
    let result = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles([opened.publicKey], for: .opened) }
    #expect(result.found == [opened.publicKey])
    #expect(try bed.store.events(matching: Filter(ids: [list.id])).count == 1)
    let questions = Self.questions(to: Self.full, in: bed)
    #expect(questions.map(\.count) == [50, 50])
    #expect(questions.last?.contains(opened.publicKey) == true)
    await bed.advance(by: .seconds(50))
    #expect(Self.questions(to: Self.full, in: bed).count == 2, "the minute did not start anew")
  }

  @Test func inLowDataModeOnlyAnOpenedProfileIsAskedFor() async throws {
    let bed = try await Self.world(full: Self.strangers.map { Self.profile($0) })
    await bed.sync.setNetworkPath(
      NetworkPathStatus(available: true, interfaces: ["cellular"], isConstrained: true, isExpensive: true))
    await bed.settle()
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles([Self.strangers[0].publicKey]) }
    await bed.advance(by: .minutes(3))
    #expect(Self.questions(to: Self.full, in: bed).isEmpty)
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles([Self.strangers[1].publicKey], for: .opened) }
    #expect(Self.questions(to: Self.full, in: bed) == [[Self.strangers[1].publicKey]])
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.advance(by: .minutes(1))
    #expect(Self.questions(to: Self.full, in: bed).last == [Self.strangers[0].publicKey])
  }

  @Test func withMyRelaysOnlyNobodyElseIsAsked() async throws {
    let bed = try await Self.world(full: Self.strangers.map { Self.profile($0) }, mode: .ownRelays)
    let person = Self.strangers[0].publicKey
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles([person]) }
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles([person], for: .opened) }
    await bed.advance(by: .minutes(3))
    for relay in BootstrapRelays.indexes { #expect(Self.questions(to: relay, in: bed).isEmpty) }
  }

  /// Where its author writes is not known, so a quoted post is not found at first. The card says so and waits for
  /// nothing; when the author's relay list comes from the index relay, the post is asked for once more.
  @Test func aQuotedPostIsAskedForAgainWhenItsAuthorsRelayListCame() async throws {
    let author = Self.strangers[0]
    let post = Fix.notes(author, count: 1)[0]
    let bed = try await Self.world(full: [Fix.relayList(author, write: [Fix.relayC])])
    bed.network.add(Fix.relay(Fix.relayC, [post]))
    let hints = [post.postName: NoteHints(author: author.publicKey)]
    let first = await SyncAnswer.wait(in: bed) { await $0.lookUpNotes([post.postName], hints: hints) }
    #expect(first == NoteLookupResult(notFound: [post.postName]))
    await bed.settle()
    #expect(try bed.store.event(id: post.id) != nil)
    #expect(Self.connections(to: Fix.relayC, in: bed) == 1)
    #expect(Self.questions(to: Self.full, kind: 10_002, in: bed) == [[author.publicKey]])
  }

  /// An author without a list anywhere is asked about once a day, however often what they wrote is quoted.
  @Test func anAuthorWithoutARelayListIsAskedAboutOnce() async throws {
    let author = Self.strangers[0]
    let posts = Fix.notes(author, count: 2)
    let bed = try await Self.world()
    for post in posts {
      let hints = [post.postName: NoteHints(author: author.publicKey)]
      _ = await SyncAnswer.wait(in: bed) { await $0.lookUpNotes([post.postName], hints: hints) }
      await bed.advance(by: .minutes(3))
    }
    for relay in BootstrapRelays.indexes { #expect(Self.questions(to: relay, kind: 10_002, in: bed).count == 1) }
  }

  /// The connection kept for the next question is nobody's hindrance: a quoted post gets its place.
  @Test func aKeptConnectionGivesItsPlace() async throws {
    let bed = try await Self.world(full: Self.strangers.map { Self.profile($0) }, socketCap: 4)
    _ = await SyncAnswer.wait(in: bed) { await $0.lookUpProfiles(Self.strangers[0..<60].map(\.publicKey)) }
    await bed.settle()
    #expect(await bed.sync.sessions[Self.full] != nil)
    #expect(await bed.sync.sessions.count == 4)
    let post = Fix.notes(Self.strangers[0], count: 1)[0]
    bed.network.add(Fix.relay(Fix.relayC, [post]))
    let hints = [post.postName: NoteHints(explicit: [Fix.relayC.string])]
    let found = await SyncAnswer.wait(in: bed) { await $0.lookUpNotes([post.postName], hints: hints) }
    #expect(found == NoteLookupResult(found: [post.postName]))
    #expect(await bed.sync.sessions[Self.full] == nil)
  }
}
