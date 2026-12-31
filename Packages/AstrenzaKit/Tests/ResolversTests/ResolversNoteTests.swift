import AstrenzaCore
import NostrKit
import NostrTestSupport
import ResolverCore
import SyncCore
import Synchronization
import Testing

@testable import Resolvers

/// The resolvers' by-id reads of quoted and reposted notes (decision 0002, "Resolvers", by-id reads): batches through
/// the sync with the window's hints, the ends without a note as results, and the tap of mobile data mode.
@Suite(.hangCap)
struct ResolversNoteTests {
  /// One call of the sync's by-id lookup.
  struct Call: Equatable {
    let ids: [PostName]
    let hints: [PostName: NoteHints]
    let tapped: Bool
  }

  /// The calls the sync got, in order.
  final class Calls: Sendable {
    private let calls = Mutex<[Call]>([])
    var all: [Call] { calls.withLock { $0 } }
    func append(_ call: Call) { calls.withLock { $0.append(call) } }
  }

  static func notes(_ count: Int) -> [PostName] {
    (0..<count).map { TestSigner(label: "resolvers-note").sign(createdAt: 10, kind: 1, content: "note \($0)").postName }
  }

  static func resolvers(
    _ calls: Calls, answer: @escaping @Sendable ([PostName]) -> NoteLookupResult
  ) -> Resolvers {
    Resolvers(
      environment: ResolversShellTests.environment(
        nip05: TableNIP05([:]), downloads: FakeDownloads(),
        lookUpNotes: { ids, hints, tapped in
          calls.append(Call(ids: ids, hints: hints, tapped: tapped))
          return answer(ids)
        }))
  }

  /// The lists hear whom a relay answered about. A profile stored before that nobody answered about stays old.
  @Test func onlyAProfileARelayAnsweredAboutCountsAsAskedFor() async {
    let people = (0..<2).map { TestSigner(label: "resolvers-old-\($0)").publicKey }
    let resolvers = Resolvers(
      environment: ResolversShellTests.environment(
        nip05: TableNIP05([:]), downloads: FakeDownloads(),
        lookUp: { ProfileLookupResult(found: Set($0), answered: [people[0]]) }))
    let stream = await resolvers.results()
    await resolvers.send(.window(visible: people.map(ResolveJob.freshProfile), ahead: []))
    #expect(await ResolversShellTests.collect(stream, count: 1) == [.profilesAsked([people[0]])])
    await resolvers.jobsEnded()
    #expect(await Set(resolvers.scheduler.failedUntil.keys) == [.freshProfile(people[1]), .profile(people[1])])
  }

  /// Notes are looked up in batches through the sync, with the hints the window sent beside its jobs; the notes the
  /// lookup ended without come back as a result, the found ones through the store. Each waits the scheduler's retry.
  @Test func notesAreLookedUpInBatchesWithTheWindowsHints() async throws {
    let notes = Self.notes(3)
    let hints = Dictionary(uniqueKeysWithValues: notes.map { ($0, NoteHints(explicit: ["wss://hint.example.com"])) })
    let calls = Calls()
    let resolvers = Self.resolvers(calls) { _ in
      NoteLookupResult(found: [notes[0]], notFound: [notes[1]], failed: [notes[2]])
    }
    let stream = await resolvers.results()
    await resolvers.send(.window(visible: notes.map(ResolveJob.note), ahead: []), noteHints: hints)
    await resolvers.jobsEnded()
    #expect(calls.all == [Call(ids: notes, hints: hints, tapped: false)])
    #expect(
      await ResolversShellTests.collect(stream, count: 1) == [.notes(notFound: [notes[1]], failed: [notes[2]])])
    #expect(await resolvers.scheduler.noteBatches.isEmpty)
    let waiting: Set<ResolveJob> = [.note(notes[1]), .note(notes[2])]
    #expect(await Set(resolvers.scheduler.failedUntil.keys) == waiting)
  }

  /// R7: in mobile data mode a note's lookup starts on its own (the sync asks only open sessions); a tap on its card's
  /// load button asks again at once, with the full plan.
  @Test func aTappedNoteInMobileDataModeRunsTheFullPlan() async throws {
    let note = Self.notes(1)[0]
    let calls = Calls()
    let resolvers = Self.resolvers(calls) { ids in NoteLookupResult(notFound: Set(ids)) }
    await resolvers.send(.mobileData(true))
    await resolvers.send(.window(visible: [.note(note)], ahead: []), noteHints: [:])
    await resolvers.jobsEnded()
    await resolvers.send(.tapped(.note(note)))
    await resolvers.jobsEnded()
    #expect(calls.all.map(\.tapped) == [false, true])
  }
}
