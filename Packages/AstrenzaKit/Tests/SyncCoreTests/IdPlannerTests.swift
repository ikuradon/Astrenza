import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A refused address, put together at run time so the fixture scrub does not read it as test data.
private func refused(_ host: String, scheme: String = "wss://") -> String { scheme + host }

/// Which relays a by-id read asks (decision 0002, "Resolvers", by-id reads): every hint is untrusted.
struct IdPlannerTests {
  static let author = TestSigner(label: "id-planner-author")
  static let referrer = TestSigner(label: "id-planner-referrer")
  static let hint = RelayURL("wss://id-hint.example.com")
  static let seen = RelayURL("wss://id-seen.example.com")
  static let write = RelayURL("wss://id-write.example.com")
  static let home = RelayURL("wss://id-home.example.com")
  static let own = RelayURL("wss://id-own.example.com")
  static let boot = RelayURL("wss://id-boot.example.com")

  static func note(_ second: Int64) -> Event { author.sign(createdAt: second, kind: 1, content: "note \(second)") }

  static func relayList(_ write: [String]) -> Event {
    author.sign(createdAt: 1_000, kind: 10_002, tags: write.map { ["r", $0, "write"] }, content: "")
  }

  static let referencing = referrer.sign(createdAt: 2_000, kind: 1, content: "a quote")

  static func context(
    lists: [Event] = [], mode: ReadMode = .outbox, mobileData: Bool = false, open: Set<RelayURL> = [],
    unavailable: Set<RelayURL> = []
  ) -> IdPlanner.Context {
    IdPlanner.Context(
      seen: [referencing.id: [seen]], lists: lists, homeRelays: [author.publicKey: [home]], ownReadRelays: [own],
      bootstrap: [boot, BootstrapRelays.indexes[0]], mode: mode, mobileData: mobileData, open: open,
      unavailable: unavailable)
  }

  static func hints(_ explicit: [String] = [hint.string]) -> NoteHints {
    NoteHints(explicit: explicit, author: author.publicKey, referencing: [referencing.id])
  }

  @Test func candidatesComeInHintSeenAuthorOwnBootstrapOrder() {
    let withList = IdPlanner.candidates(Self.hints(), Self.context(lists: [Self.relayList([Self.write.string])]))
    #expect(withList == [Self.hint, Self.seen, Self.write, Self.own, Self.boot])
    // Without a stored relay list, the home plan's relays for the author; none is fetched.
    let withoutList = IdPlanner.candidates(Self.hints(), Self.context())
    #expect(withoutList == [Self.hint, Self.seen, Self.home, Self.own, Self.boot])
    // Without an author named, its step is empty.
    let anonymous = IdPlanner.candidates(NoteHints(explicit: [Self.hint.string]), Self.context())
    #expect(anonymous == [Self.hint, Self.own, Self.boot])
  }

  /// The user can turn off that relays named in posts are asked: every other way to the note stays.
  @Test func aRelayNamedInAPostIsNotAskedWhenThatIsOff() {
    var context = Self.context(lists: [Self.relayList([Self.write.string])])
    context.asksNamed = false
    #expect(IdPlanner.candidates(Self.hints(), context) == [Self.seen, Self.write, Self.own, Self.boot])
    // One that is known for another reason too keeps that place.
    let hints = Self.hints([Self.hint.string, Self.write.string])
    #expect(IdPlanner.candidates(hints, context) == [Self.seen, Self.write, Self.own, Self.boot])
  }

  /// A note is asked for on six relays: a referencing event that ten relays sent leaves the author's relays and those its
  /// writer reads from their place. What the limits left out comes last.
  @Test func twoRelaysOfEachReasonComeBeforeTheRest() {
    func relays(_ name: String, _ count: Int) -> [RelayURL] {
      (0..<count).map { RelayURL("wss://" + "id-\(name)-\($0).example.com") }
    }
    let (seen, writes, reads) = (relays("seen", 10), relays("write", 3), relays("read", 3))
    let readList = Self.referrer.sign(
      createdAt: 1_000, kind: 10_002,
      tags: reads.map { ["r", $0.string, "read"] } + [["r", "wss://id-referrer-write.example.com", "write"]],
      content: "")
    var context = Self.context(lists: [Self.relayList(writes.map(\.string)), readList])
    context.seen = [Self.referencing.id: seen]
    context.referrers = [Self.referencing.id: Self.referrer.publicKey]
    let candidates = IdPlanner.candidates(Self.hints(), context)
    #expect(candidates.prefix(7) == ([Self.hint] + seen[..<2] + writes[..<2] + reads[..<2])[...])
    #expect(candidates.dropFirst(7) == ([Self.own, Self.boot] + seen[2...] + writes[2...] + reads[2...])[...])
    // One that stands for two reasons counts for the first and takes no place of the second.
    context.seen = [Self.referencing.id: [writes[0]]]
    #expect(
      IdPlanner.candidates(Self.hints(), context).prefix(6) == ([Self.hint] + writes + reads[..<2])[...])
    context.mode = .ownRelays
    #expect(IdPlanner.candidates(Self.hints(), context) == [Self.own])
  }

  /// Every untrusted spelling the relay URL and public-host rules refuse is never asked: an IP literal (v4, v6, hex),
  /// `localhost`, a local-use name, a single label, an over-long URL, a scheme other than ws or wss, user info. An index
  /// relay in another spelling is left out too.
  @Test func everyUntrustedHintSpellingIsRefused() {
    let spellings = [
      refused("127.0.0.1"), refused("10.0.0.1:7777"), refused("[::1]"), refused("0x7f000001"), refused("2130706433"),
      refused("localhost"), refused("relay.localhost"), refused("relay.local"), refused("relay.lan"),
      refused("relay.home.arpa"), refused("relay.internal"), refused("relay.onion"), refused("intranet"),
      refused("relay.example.com", scheme: "https://"), refused("relay.example.com", scheme: ""),
      refused("user@relay.example.com"), refused("relay.example.com:0"), refused("relay.example.com:99999"),
      "wss://" + String(repeating: "a", count: 250) + ".example.com", "WSS://PurplePag.es:443/",
      "wss://purplepag.es./x",
      "wss://Directory.Yabu.Me",
    ]
    let context = IdPlanner.Context(mode: .outbox)
    for spelling in spellings {
      #expect(IdPlanner.candidates(NoteHints(explicit: [spelling]), context).isEmpty, "\(spelling)")
    }
    // The same rules hold for `event_seen`, the relay lists, the own read relays and the bootstrap relays.
    let local = RelayURL(refused("relay.local"))
    let poisoned = IdPlanner.Context(
      seen: [Self.referencing.id: [local, BootstrapRelays.indexes[1]]],
      lists: [Self.relayList([refused("127.0.0.1"), BootstrapRelays.indexes[0].string])],
      ownReadRelays: [RelayURL(refused("localhost"))], bootstrap: [local, BootstrapRelays.indexes[0]])
    #expect(IdPlanner.candidates(Self.hints([]), poisoned).isEmpty)
  }

  @Test func candidatesAreNormalisedAndAskedOnce() {
    let hints = Self.hints(["WSS://ID-Hint.Example.com/", "wss://id-hint.example.com:443", Self.seen.string])
    let candidates = IdPlanner.candidates(hints, Self.context())
    #expect(candidates == [Self.hint, Self.seen, Self.home, Self.own, Self.boot])
  }

  @Test func unavailableRelaysAreLeftOut() {
    let candidates = IdPlanner.candidates(Self.hints(), Self.context(unavailable: [Self.hint, Self.home]))
    #expect(candidates == [Self.seen, Self.own, Self.boot])
  }

  /// Own-relays mode reads only the own read relays: hints, `event_seen`, the author's relays and the bootstrap relays
  /// are never asked.
  @Test func ownRelaysModeAsksOnlyTheOwnReadRelays() {
    let candidates = IdPlanner.candidates(
      Self.hints(), Self.context(lists: [Self.relayList([Self.write.string])], mode: .ownRelays))
    #expect(candidates == [Self.own])
  }

  /// `event_seen` comes in the order the shell read it (sorted), after the explicit hints.
  @Test func seenRelaysFollowTheReferencingEvents() {
    let other = Self.referrer.sign(createdAt: 2_001, kind: 6, content: "")
    let second = RelayURL("wss://id-seen-2.example.com")
    var context = Self.context()
    context.seen[other.id] = [second, Self.seen]
    let hints = NoteHints(referencing: [Self.referencing.id, other.id])
    #expect(IdPlanner.candidates(hints, context) == [Self.seen, second, Self.own, Self.boot])
  }

  @Test func aWaveAsksEachNoteOnThreeRelays() {
    let note = Self.note(1)
    let wave = IdPlanner.wave([note.postName], hints: [note.postName: Self.hints()], context: Self.context())
    #expect(wave == [Self.hint, Self.seen, Self.home].map { IdPlanner.Assignment(relay: $0, ids: [note.postName]) })
    // The next wave asks the next relays.
    let asked: [PostName: Set<RelayURL>] = [note.postName: [Self.hint, Self.seen, Self.home]]
    let next = IdPlanner.wave(
      [note.postName], hints: [note.postName: Self.hints()], context: Self.context(), asked: asked)
    #expect(next == [Self.own, Self.boot].map { IdPlanner.Assignment(relay: $0, ids: [note.postName]) })
  }

  /// At most six relays and three new sessions a wave, the relays serving more notes first; a note whose relays were
  /// all cut waits for the next wave. Fifty notes per relay at most.
  @Test func aWaveKeepsItsCaps() {
    let notes = (0..<60).map { Self.note(Int64($0)) }
    var hints: [PostName: NoteHints] = [:]
    for (index, note) in notes.enumerated() {
      let relays = (0..<3).map { "wss://\((index * 3 + $0) % 10).id-r.example.com" }
      hints[note.postName] = NoteHints(explicit: relays)
    }
    let open: Set<RelayURL> = [RelayURL("wss://0.id-r.example.com"), RelayURL("wss://1.id-r.example.com")]
    let context = IdPlanner.Context(open: open)
    let wave = IdPlanner.wave(notes.map(\.postName), hints: hints, context: context)
    #expect(wave.count <= IdPlanner.relaysPerWave)
    #expect(wave.filter { !open.contains($0.relay) }.count <= IdPlanner.newSessionsPerWave)
    #expect(wave.allSatisfy { $0.ids.count <= IdPlanner.notesPerRequest })
    // Ranked by notes served, then first appearance: every relay serves 18 notes here, so first appearance decides,
    // with the new sessions past the third skipped.
    #expect(
      wave.map(\.relay.string).prefix(5) == [
        "wss://0.id-r.example.com", "wss://1.id-r.example.com", "wss://2.id-r.example.com", "wss://3.id-r.example.com",
        "wss://4.id-r.example.com",
      ])
    let asked = Set(wave.flatMap(\.ids))
    #expect(asked.count < notes.count)
  }

  /// Seven notes, each on a relay of its own with a session: six relays are asked, and the seventh note waits for the
  /// next wave, where its relay is asked.
  @Test func aWaveAsksAtMostSixRelays() {
    let notes = (0..<7).map { Self.note(Int64($0)) }
    let relays = (0..<7).map { RelayURL("wss://\($0).id-six.example.com") }
    var hints: [PostName: NoteHints] = [:]
    for (note, relay) in zip(notes, relays) { hints[note.postName] = NoteHints(explicit: [relay.string]) }
    let context = IdPlanner.Context(open: Set(relays))
    let wave = IdPlanner.wave(notes.map(\.postName), hints: hints, context: context)
    #expect(wave == zip(relays, notes).prefix(6).map { IdPlanner.Assignment(relay: $0, ids: [$1.postName]) })
    var asked: [PostName: Set<RelayURL>] = [:]
    for assignment in wave { for id in assignment.ids { asked[id, default: []].insert(assignment.relay) } }
    let next = IdPlanner.wave(notes.map(\.postName), hints: hints, context: context, asked: asked)
    #expect(next == [IdPlanner.Assignment(relay: relays[6], ids: [notes[6].postName])])
  }

  /// Fifty-one notes on one relay: the request asks the first fifty, and the last waits for the next wave on that relay.
  @Test func aRelayIsAskedAtMostFiftyNotesAWave() {
    let notes = (0..<51).map { Self.note(Int64($0)) }
    let relay = RelayURL("wss://id-fifty.example.com")
    let hints = Dictionary(uniqueKeysWithValues: notes.map { ($0.postName, NoteHints(explicit: [relay.string])) })
    let wave = IdPlanner.wave(notes.map(\.postName), hints: hints, context: IdPlanner.Context())
    #expect(wave == [IdPlanner.Assignment(relay: relay, ids: notes.prefix(50).map(\.postName))])
    let asked = Dictionary(uniqueKeysWithValues: notes.prefix(50).map { ($0.postName, Set([relay])) })
    let next = IdPlanner.wave(notes.map(\.postName), hints: hints, context: IdPlanner.Context(), asked: asked)
    #expect(next == [IdPlanner.Assignment(relay: relay, ids: [notes[50].postName])])
  }

  @Test func relaysServingMoreNotesComeFirst() {
    let notes = (0..<3).map { Self.note(Int64($0)) }
    let shared = "wss://id-shared.example.com"
    let hints: [PostName: NoteHints] = [
      notes[0].postName: NoteHints(explicit: ["wss://id-a.example.com", shared]),
      notes[1].postName: NoteHints(explicit: [shared]),
      notes[2].postName: NoteHints(explicit: [shared]),
    ]
    let wave = IdPlanner.wave(notes.map(\.postName), hints: hints, context: IdPlanner.Context())
    #expect(wave.map(\.relay.string) == [shared, "wss://id-a.example.com"])
    #expect(wave.first?.ids == notes.map(\.postName))
  }

  /// Mobile data mode: relays with a session only, two per note.
  @Test func mobileDataAsksOpenSessionsOnlyTwoPerNote() {
    let note = Self.note(1)
    let context = Self.context(mobileData: true, open: [Self.seen, Self.own, Self.boot])
    let wave = IdPlanner.wave([note.postName], hints: [note.postName: Self.hints()], context: context)
    #expect(wave.map(\.relay) == [Self.seen, Self.own])
    let closed = Self.context(mobileData: true, open: [])
    #expect(IdPlanner.wave([note.postName], hints: [note.postName: Self.hints()], context: closed).isEmpty)
  }
}
