import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// The materializer's classification bounds after a deletion (decision 0002, M2b-6b): the newest bound holds a
/// removed post while its row may still be shown, and recovers once the removal applied.
struct HomeMaterializerBoundsTests {
  let alice = TestSigner(label: "bounds-alice")
  let bob = TestSigner(label: "bounds-bob")

  private func note(_ signer: TestSigner, _ second: Int64) -> Event {
    signer.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

  private func deletion(_ signer: TestSigner, _ second: Int64, of ids: [EventID]) -> Event {
    signer.sign(createdAt: second, kind: 5, tags: ids.map { ["e", $0.hex] }, content: "")
  }

  private func materializer() -> HomeMaterializer {
    HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
  }

  /// The newest bound holds a removed post until its removal applied, then goes back to the newest post that can
  /// still be shown.
  @Test func theNewestBoundRecoversOnceTheRemovalApplied() {
    var home = materializer()
    _ = home.start([note(alice, 300), note(alice, 200)], cut: false)
    let future = note(bob, 10_000)
    #expect(home.ingest([future]).top == [future.id])
    #expect(home.ingest([deletion(bob, 10_001, of: [future.id])]).removed == [future.id])
    let waiting = note(alice, 400)
    #expect(home.ingest([waiting]).late == [waiting.id])
    // A removal that is not the newest bound changes nothing.
    home.removalApplied(waiting.id)
    let next = note(bob, 500)
    #expect(home.ingest([next]).late == [next.id])
    home.removalApplied(future.id)
    let top = note(bob, 450)
    #expect(home.ingest([top]).late == [top.id])
    let newer = note(bob, 600)
    #expect(home.ingest([newer]).top == [newer.id])
  }

  /// Every accepted post removed: the newest bound falls back to the oldest one, so a newer post is a top insert (not
  /// a late one judged on an empty list), and an older one is appended.
  @Test func withEveryPostRemovedANewerPostIsATopInsert() {
    var home = materializer()
    let only = note(alice, 300)
    _ = home.start([only], cut: false)
    #expect(home.ingest([deletion(alice, 301, of: [only.id])]).removed == [only.id])
    home.removalApplied(only.id)
    let newer = note(bob, 400)
    let update = home.ingest([newer])
    #expect(update.top == [newer.id] && update.late.isEmpty, "\(update)")
    let older = note(bob, 200)
    #expect(home.ingest([older]).appended == [older.id])
  }
}
