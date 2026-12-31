import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A connection made for a question or a post stays for the next one, and gives its place to whoever needs one
/// (decision 0002, "Query layer").
@Suite(.serialized, .hangCap)
struct SyncShellIdleSessionTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests
  typealias Outbox = SyncShellOutboxTests

  static let quoted = (0..<10).map {
    Notes.stranger.sign(createdAt: Fix.now - 50_000 - Int64($0), kind: 1, content: "quote \($0)")
  }

  /// A list scrolled past ten quotes from a relay nothing else is read from.
  @Test func tenQuotesOnOneRelayWithinAMinuteAreOneConnection() async throws {
    let bed = try await Notes.world(onHint: Self.quoted)
    for note in Self.quoted {
      let result = await Notes.lookUp([note.postName], hints: Notes.hints(note.postName), in: bed)
      #expect(result.found == [note.postName])
      await bed.advance(by: .seconds(6))
    }
    #expect(bed.opens(Notes.hint) == 1)
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions[Notes.hint] == nil)
  }

  /// Nobody asks there now, so nobody connects there again when the relay hangs up.
  @Test func anIdleConnectionTheRelayClosesIsNotMadeAgain() async throws {
    let bed = try await Notes.world()
    #expect(await Notes.lookUp(in: bed).found == [Notes.target.postName])
    await bed.drop(Notes.hint)
    await bed.advance(by: .minutes(1))
    #expect(bed.opens(Notes.hint) == 1)
    #expect(await bed.sync.sessions[Notes.hint] == nil)
  }

  @Test func whatIsWrittenWithinAMomentGoesOverOneConnection() async throws {
    let bed = try Outbox.world()
    let posts = (0..<3).map { Outbox.post("part \($0)") }
    for post in posts {
      try await bed.sync.publish(post)
      await bed.settle()
      await bed.advance(by: .seconds(20))
    }
    for post in posts { #expect(Outbox.holds(Fix.own, post, in: bed)) }
    #expect(bed.opens(Fix.own) == 1 && bed.opens(Fix.relayA) == 1)
  }

  /// Whoever finds every socket taken: a list, a quote, or a post.
  enum Asker: CaseIterable { case query, quote, post }

  /// Home has three of four sockets, and the last one is unused since a moment ago.
  @Test(arguments: Asker.allCases)
  func anIdleConnectionGivesItsPlace(to asker: Asker) async throws {
    let bed = try await QueryWorld.besideHome(socketCap: 4)
    let idle = RelayURL("wss://idle.example.com")
    bed.network.add(Fix.relay(idle, [Self.quoted[0]]))
    bed.network.add(Fix.relay(Notes.hint, [Notes.target]))
    let hints = [Self.quoted[0].postName: NoteHints(explicit: [idle.string], author: nil)]
    #expect(await Notes.lookUp([Self.quoted[0].postName], hints: hints, in: bed).found.count == 1)
    let before = Set(await bed.sync.sessions.keys)
    #expect(before.count == 4 && before.contains(idle))
    let home = before.subtracting([idle])
    var asked = Fix.relayC
    switch asker {
    case .query:
      let reader = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
      #expect(await QueryWorld.ended(reader, in: bed) == .complete)
    case .quote:
      #expect(await Notes.lookUp(in: bed).found == [Notes.target.postName])
      asked = Notes.hint
    case .post:
      let reader = Fix.authors[1].sign(
        createdAt: Fix.now, kind: 10_002, tags: [["r", Fix.relayC.string, "read"]], content: "")
      try await QueryWorld.storeList(reader, in: bed)
      let post = Outbox.post(to: [Fix.authors[1]])
      try await bed.sync.publish(post)
      await bed.settle()
      #expect(Outbox.holds(Fix.relayC, post, in: bed))
    }
    #expect(Set(await bed.sync.sessions.keys) == home.union([asked]))
  }

  /// Home itself: a plan that needs one socket more than before.
  @Test func anIdleConnectionGivesItsPlaceToHome() async throws {
    let bed = try await Notes.world(socketCap: 3, start: false)
    #expect(await Notes.lookUp(in: bed).found == [Notes.target.postName])
    #expect(await bed.sync.sessions[Notes.hint] == .discovery)
    await bed.sync.startHome()
    await bed.settle()
    #expect(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
  }
}
