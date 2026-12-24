import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import ResolverCore

private func image(_ index: Int) -> ResolveJob { .image("https://example.com/\(index).png", .media) }

private func started(_ commands: [ResolveScheduler.Command]) -> [ResolveJob] {
  commands.compactMap { if case .start(let job) = $0 { job } else { nil } }
}

/// What the scheduler does with pictures that come through the user's picture server.
struct ResolveSchedulerPictureTests {
  let now = Instant.seconds(100)

  /// Through a picture server pictures load on mobile data without a tap, while link pages and the full search for a
  /// note still wait for one. In Low Data Mode, which comes on while the phone stays on mobile data, pictures wait
  /// again.
  @Test func picturesMayLoadOnMobileDataWhilePagesWait() {
    var scheduler = ResolveScheduler()
    let page = ResolveJob.preview("https://example.com/page")
    let id = TestSigner(label: "resolver-note").sign(createdAt: 10, kind: 1, content: "note").id
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1), page, .note(id)], ahead: [])
    #expect(scheduler.handle(window, now: now) == [.start(image(1)), .lookUpNotes([id], tapped: false)])
    #expect(scheduler.mayDownload(image(1)))
    _ = scheduler.handle(.finished(image(1), succeeded: true), now: now)
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: true)), now: now)
    #expect(started(scheduler.handle(.window(visible: [image(2), page], ahead: []), now: now)) == [image(2)])
    #expect(!scheduler.mayDownload(image(2)))
    _ = scheduler.handle(.cacheMiss(image(2)), now: now)
    #expect(scheduler.refused == [image(2)])
    // Off Low Data Mode it loads without waiting for Wi-Fi.
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    #expect(started(scheduler.handle(.window(visible: [image(2)], ahead: []), now: now)) == [image(2)])
  }

  /// A picture its server could not get on mobile data was never asked of its own site, which Wi-Fi allows: it does not
  /// wait there, also when the job of before ends after the change.
  @Test func aPictureThatOnlyTheServerWasAskedForIsAskedAgainOnWiFi() {
    var scheduler = ResolveScheduler()
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1), image(2)], ahead: [])
    #expect(started(scheduler.handle(window, now: now)) == [image(1), image(2)])
    _ = scheduler.handle(.finished(image(1), succeeded: false), now: now)
    #expect(started(scheduler.handle(window, now: now)).isEmpty)
    #expect(started(scheduler.handle(.mobileData(false), now: now)) == [image(1)])
    _ = scheduler.handle(.finished(image(2), succeeded: false), now: now)
    #expect(started(scheduler.handle(window, now: now)) == [image(2)])
    _ = scheduler.handle(.finished(image(1), succeeded: false), now: now)
    #expect(started(scheduler.handle(window, now: now)).isEmpty, "there it waits like any other")
  }
}
