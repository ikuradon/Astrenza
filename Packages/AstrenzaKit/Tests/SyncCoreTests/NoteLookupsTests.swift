import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The waves of a by-id lookup and how each note ends (decision 0002, "Resolvers", by-id reads).
struct NoteLookupsTests {
  static let author = TestSigner(label: "note-lookups-author")
  static let relays = (0..<6).map { RelayURL("wss://\($0).note-lookup.example.com") }
  static let notes = (0..<3).map { author.sign(createdAt: Int64($0), kind: 1, content: "note \($0)") }

  /// Each note hinted on three relays of its own, the second named with its author.
  static var hints: [PostName: NoteHints] {
    var hints: [PostName: NoteHints] = [:]
    hints[notes[0].postName] = NoteHints(explicit: relays[0..<3].map(\.string))
    hints[notes[1].postName] = NoteHints(explicit: relays[0..<3].map(\.string), author: author.publicKey)
    hints[notes[2].postName] = NoteHints(explicit: relays[3..<6].map(\.string))
    return hints
  }

  static func requests(_ wave: NoteLookups.Wave) -> [NoteRequest] {
    if case .requests(let requests) = wave { return requests }
    Issue.record("the lookup ended: \(wave)")
    return []
  }

  static func result(_ wave: NoteLookups.Wave) -> NoteLookupResult? {
    if case .ended(let result) = wave { return result }
    return nil
  }

  /// One fetch per relay with the notes by id and the deletions of the notes whose author is named; nothing that pages.
  @Test func aWaveSendsTheIdsAndTheNamedAuthorsDeletions() throws {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let lookup = lookups.start(ids, hints: Self.hints, mobileData: false)
    let sent = Self.requests(lookups.nextWave(lookup, found: [], context: IdPlanner.Context(open: Set(Self.relays))))
    #expect(sent.map(\.relay) == Self.relays)
    let first = try #require(sent.first)
    #expect(NoteLookups.isLookup(first.spec.id))
    #expect(first.spec.mode == .fetch)
    #expect(first.ids == [ids[0], ids[1]])
    #expect(first.spec.filters.count == 2)
    // Whatever may stand for a post, and never a list that counts for a person.
    #expect(NoteLookups.kinds == [1, 6, 16, 20, 21, 22, 1068, 1111, 9802, 30023])
    #expect(
      first.spec.filters[0] == Filter(ids: [Self.notes[0].id, Self.notes[1].id], kinds: NoteLookups.kinds, limit: 2))
    #expect(
      first.spec.filters[1]
        == Filter(authors: [Self.author.publicKey], kinds: [5], tagValues: ["e": [Self.notes[1].id.hex]]))
    // A note whose author no reference names gets no deletion filter.
    #expect(sent.last?.spec.filters == [Filter(ids: [Self.notes[2].id], kinds: NoteLookups.kinds, limit: 1)])
  }

  /// Not found: every relay asked answered without the note. Any other end of any relay asked fails it.
  @Test func notFoundNeedsEveryAskedRelayToAnswer() {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let lookup = lookups.start(ids, hints: Self.hints, mobileData: true)
    let sent = Self.requests(
      lookups.nextWave(lookup, found: [], context: IdPlanner.Context(mobileData: true, open: Set(Self.relays))))
    #expect(sent.count == 4)
    var ended: Int?
    for request in sent {
      // The relay that asks for the third note does not answer.
      ended = lookups.finished(request.spec.id, answered: request.relay != Self.relays[3])
    }
    #expect(ended == lookup)
    let result = Self.result(lookups.nextWave(lookup, found: [ids[0]], context: IdPlanner.Context()))
    #expect(result == NoteLookupResult(found: [ids[0]], notFound: [ids[1]], failed: [ids[2]]))
    #expect(!lookups.isRunning(lookup))
    #expect(lookups.lookup(asking: ids[1]) == nil)
  }

  /// What a repost carries is taken only for a note a relay answered for, which was asked for its author's deletion too.
  @Test func aNoteNobodyAnsweredForIsNotKnownToStand() {
    var lookups = NoteLookups()
    let ids = Array(Self.notes.prefix(3).map(\.postName))
    let hints = [
      ids[0]: NoteHints(explicit: [Self.relays[0].string], author: Self.author.publicKey),
      ids[1]: NoteHints(explicit: [Self.relays[1].string], author: Self.author.publicKey),
      ids[2]: NoteHints(explicit: [Self.relays[0].string]),
    ]
    let lookup = lookups.start(ids, hints: hints, mobileData: true)
    let context = IdPlanner.Context(mobileData: true, open: Set(Self.relays[0...1]))
    for request in Self.requests(lookups.nextWave(lookup, found: [], context: context)) {
      _ = lookups.finished(request.spec.id, answered: request.relay == Self.relays[0])
    }
    #expect(lookups.answered(by: lookup) == [ids[0]: hints[ids[0]]])
  }

  /// The second wave asks the notes the first did not find, on relays not asked yet, and only after the first ended.
  @Test func theSecondWaveAsksTheMissingNotesOnTheNextRelays() {
    var lookups = NoteLookups()
    let ids = [Self.notes[0].postName]
    // Three named relays (all a reference keeps), then three bootstrap relays.
    let hints = [ids[0]: NoteHints(explicit: Self.relays[0..<3].map(\.string))]
    let context = IdPlanner.Context(bootstrap: Array(Self.relays[3..<6]))
    let lookup = lookups.start(ids, hints: hints, mobileData: false)
    let first = Self.requests(lookups.nextWave(lookup, found: [], context: context))
    #expect(first.map(\.relay) == Array(Self.relays[0..<3]))
    #expect(lookups.finished(first[0].spec.id, answered: true) == nil)
    #expect(lookups.waveRunning(lookup))
    #expect(lookups.finished(first[1].spec.id, answered: true) == nil)
    #expect(lookups.finished(first[2].spec.id, answered: true) == lookup)
    let second = Self.requests(lookups.nextWave(lookup, found: [], context: context))
    #expect(second.map(\.relay) == Array(Self.relays[3..<6]))
    for request in second { _ = lookups.finished(request.spec.id, answered: true) }
    // Two waves at most, whatever is left.
    let result = Self.result(lookups.nextWave(lookup, found: [], context: context))
    #expect(result == NoteLookupResult(notFound: [ids[0]]))
  }

  /// Every note has further candidates (the bootstrap relays): the second wave asks them for the notes the first did
  /// not find only.
  @Test func aNoteFoundInTheFirstWaveIsNotAskedAgain() {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let lookup = lookups.start(ids, hints: Self.hints, mobileData: false)
    let bootstrap = (0..<3).map { RelayURL("wss://\($0).note-lookup-boot.example.com") }
    let context = IdPlanner.Context(bootstrap: bootstrap, open: Set(Self.relays + bootstrap))
    for request in Self.requests(lookups.nextWave(lookup, found: [], context: context)) {
      _ = lookups.finished(request.spec.id, answered: true)
    }
    let second = Self.requests(lookups.nextWave(lookup, found: [ids[0]], context: context))
    #expect(second.map(\.relay) == bootstrap)
    #expect(second.allSatisfy { $0.ids == [ids[1], ids[2]] }, "\(second.map(\.ids))")
    for request in second { _ = lookups.finished(request.spec.id, answered: true) }
    let result = Self.result(lookups.nextWave(lookup, found: [ids[0]], context: context))
    #expect(result == NoteLookupResult(found: [ids[0]], notFound: [ids[1], ids[2]]))
  }

  /// Nothing is missing after the first wave: no second wave, and the lookup ends.
  @Test func aLookupWhoseNotesWereAllFoundEndsAfterTheFirstWave() {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let lookup = lookups.start(ids, hints: Self.hints, mobileData: false)
    let context = IdPlanner.Context(bootstrap: [RelayURL("wss://note-lookup-boot.example.com")], open: Set(Self.relays))
    for request in Self.requests(lookups.nextWave(lookup, found: [], context: context)) {
      _ = lookups.finished(request.spec.id, answered: true)
    }
    let result = Self.result(lookups.nextWave(lookup, found: Set(ids), context: context))
    #expect(result == NoteLookupResult(found: Set(ids)))
  }

  /// A note a relay sent but the store did not write, and every note of a lookup whose store read failed, fail: neither
  /// is known not to exist.
  @Test func aNoteTheStoreDidNotWriteOrReadFails() {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let context = IdPlanner.Context(open: Set(Self.relays))
    let written = lookups.start([ids[0], ids[1]], hints: Self.hints, mobileData: false)
    for request in Self.requests(lookups.nextWave(written, found: [], context: context)) {
      // A note the request did not ask for changes nothing.
      lookups.unstored([Self.notes[0], Self.notes[2]], by: request.spec.id)
      _ = lookups.finished(request.spec.id, answered: true)
    }
    let afterWrite = Self.result(lookups.nextWave(written, found: [], context: context))
    #expect(afterWrite == NoteLookupResult(notFound: [ids[1]], failed: [ids[0]]))
    let read = lookups.start([ids[2]], hints: Self.hints, mobileData: false)
    let sent = Self.requests(lookups.nextWave(read, found: [], context: context))
    lookups.storeUnread(read)
    for request in sent { _ = lookups.finished(request.spec.id, answered: true) }
    #expect(Self.result(lookups.nextWave(read, found: [], context: context)) == NoteLookupResult(failed: [ids[2]]))
  }

  /// The deadline ends the wave: its requests still running are cancelled and fail their notes.
  @Test func theDeadlineCancelsTheWavesRequestsAndFailsTheirNotes() {
    var lookups = NoteLookups()
    let ids = [Self.notes[0].postName]
    let lookup = lookups.start(ids, hints: [ids[0]: NoteHints(explicit: [Self.relays[0].string])], mobileData: true)
    let sent = Self.requests(
      lookups.nextWave(lookup, found: [], context: IdPlanner.Context(mobileData: true, open: [Self.relays[0]])))
    let cancelled = lookups.expire(lookup)
    #expect(cancelled.map(\.id) == sent.map(\.spec.id))
    #expect(cancelled.map(\.relay) == [Self.relays[0]])
    #expect(!lookups.waveRunning(lookup))
    // A late end of a cancelled request changes nothing.
    #expect(lookups.finished(sent[0].spec.id, answered: true) == nil)
    let result = Self.result(lookups.nextWave(lookup, found: [], context: IdPlanner.Context()))
    #expect(result == NoteLookupResult(failed: [ids[0]]))
  }

  /// No relay to ask fails the note; a lookup of nothing ends at once.
  @Test func aNoteWithNoRelayFails() {
    var lookups = NoteLookups()
    let ids = [Self.notes[0].postName]
    let lookup = lookups.start(ids, hints: [:], mobileData: false)
    let result = Self.result(lookups.nextWave(lookup, found: [], context: IdPlanner.Context()))
    #expect(result == NoteLookupResult(failed: [ids[0]]))
  }

  /// A note a running lookup asks for is not asked again: the second caller waits for that lookup.
  @Test func aRunningLookupSharesItsNotes() {
    var lookups = NoteLookups()
    let ids = Self.notes.map(\.postName)
    let first = lookups.start([ids[0], ids[1]], hints: Self.hints, mobileData: false)
    #expect(lookups.lookup(asking: ids[1]) == first)
    #expect(lookups.lookup(asking: ids[2]) == nil)
    let second = lookups.start([ids[1], ids[2], ids[2]], hints: Self.hints, mobileData: false)
    let sent = Self.requests(lookups.nextWave(second, found: [], context: IdPlanner.Context()))
    #expect(Set(sent.flatMap(\.ids)) == [ids[2]])
    #expect(lookups.lookup(asking: ids[1]) == first)
  }
}
