import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import ResolverCore

/// What starts while the list moves (decision 0002, "Scheduling").
struct ResolveSchedulerMotionTests {
  let now = Instant.seconds(100)

  private func image(_ number: Int, _ use: ImageUse = .media) -> ResolveJob {
    .image("https://img.example.com/\(number).png", use)
  }

  /// Pictures and names start under the finger. A page, an address, a note and the preview server's question wait until
  /// the list rests.
  @Test func picturesAndNamesStartWhileTheListMoves() {
    var scheduler = ResolveScheduler()
    let person = TestSigner(label: "resolver-motion")
    let author = person.publicKey
    let note = person.sign(createdAt: 10, kind: 1, content: "quoted").postName
    let address = NIP05Address.valid("alice@example.com")
    _ = scheduler.handle(.moving(true), now: now)
    let window = ResolveScheduler.Input.window(
      visible: [image(1), .profile(author), .preview("https://example.com/page"), .nip05(author, address: address)],
      ahead: [image(2, .avatar), .note(note), .facts("https://example.com/a.png")])
    let moving = scheduler.handle(window, now: now)
    #expect(moving == [.start(image(1)), .start(image(2, .avatar)), .lookUpProfiles([author])])
    let resting = scheduler.handle(.moving(false), now: now)
    #expect(
      resting == [
        .start(.preview("https://example.com/page")), .start(.nip05(author, address: address)),
        .lookUpFacts(["https://example.com/a.png"]), .lookUpNotes([note], tapped: false),
      ])
  }

  /// Four pictures of rows that flew past are on their way when the rows where the list stops want theirs: they end
  /// there, did not fail, and start again when they are wanted. One that is still wanted, or was tapped, stays.
  @Test func picturesOfRowsThatWentByGiveTheirPlaces() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.window(visible: (1...4).map { image($0) }, ahead: []), now: now)
    _ = scheduler.handle(.tapped(image(4)), now: now)
    _ = scheduler.handle(.moving(true), now: now)
    #expect(scheduler.handle(.window(visible: [], ahead: []), now: now).isEmpty, "nobody waits for a place")
    let landing = scheduler.handle(.window(visible: [image(1), image(5), image(6)], ahead: [image(7)]), now: now)
    #expect(Set(landing.prefix(2)) == [.stop(image(2)), .stop(image(3))])
    #expect(landing.dropFirst(2) == [.start(image(5)), .start(image(6))])
    #expect(scheduler.running == [image(1), image(4), image(5), image(6)])
    for number in [1, 4, 5, 6] { _ = scheduler.handle(.finished(image(number), succeeded: true), now: now) }
    #expect(scheduler.handle(.window(visible: [image(2)], ahead: []), now: now) == [.start(image(2))])
  }
}
