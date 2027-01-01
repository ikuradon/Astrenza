import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import ResolverCore

private func image(_ index: Int) -> ResolveJob { .image("https://example.com/\(index).png", .media) }

private func started(_ commands: [ResolveScheduler.Command]) -> [ResolveJob] {
  commands.compactMap { if case .start(let job) = $0 { job } else { nil } }
}

/// What the scheduler does with pictures and link pages that come through the user's preview server.
struct ResolveSchedulerPictureTests {
  let now = Instant.seconds(100)

  /// Through a preview server pictures and link pages load on mobile data without a tap, while the full search for a
  /// note still waits for one. In Low Data Mode, which comes on while the phone stays on mobile data, they wait again.
  @Test func picturesAndPagesMayLoadOnMobileDataUntilLowDataMode() {
    var scheduler = ResolveScheduler()
    let page = ResolveJob.preview("https://example.com/page")
    let id = TestSigner(label: "resolver-note").sign(createdAt: 10, kind: 1, content: "note").postName
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1), page, .note(id)], ahead: [])
    #expect(scheduler.handle(window, now: now) == [.start(image(1)), .start(page), .lookUpNotes([id], tapped: false)])
    #expect(scheduler.mayDownload(image(1)))
    for job in [image(1), page] { _ = scheduler.handle(.finished(job, succeeded: true), now: now) }
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: true)), now: now)
    #expect(started(scheduler.handle(.window(visible: [image(2), page], ahead: []), now: now)) == [image(2)])
    #expect(!scheduler.mayDownload(image(2)))
    _ = scheduler.handle(.cacheMiss(image(2)), now: now)
    #expect(scheduler.refused == [image(2)])
    // Off Low Data Mode it loads without waiting for Wi-Fi.
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    #expect(started(scheduler.handle(.window(visible: [image(2)], ahead: []), now: now)) == [image(2)])
  }

  /// A picture or a page the server could not get on mobile data was never asked of its own site, which Wi-Fi allows: it
  /// does not wait there, also when the job of before ends after the change.
  @Test func whatOnlyTheServerWasAskedForIsAskedAgainOnWiFi() {
    var scheduler = ResolveScheduler()
    let page = ResolveJob.preview("https://example.com/page")
    _ = scheduler.handle(.network(ResolveNetwork(mobileData: true, picturesWait: false)), now: now)
    let window = ResolveScheduler.Input.window(visible: [image(1), image(2), page], ahead: [])
    #expect(started(scheduler.handle(window, now: now)) == [image(1), image(2), page])
    for job in [image(1), page] { _ = scheduler.handle(.finished(job, succeeded: false), now: now) }
    #expect(started(scheduler.handle(window, now: now)).isEmpty)
    #expect(started(scheduler.handle(.mobileData(false), now: now)) == [image(1), page])
    _ = scheduler.handle(.finished(image(2), succeeded: false), now: now)
    #expect(started(scheduler.handle(window, now: now)) == [image(2)])
    for job in [image(1), page] { _ = scheduler.handle(.finished(job, succeeded: false), now: now) }
    #expect(started(scheduler.handle(window, now: now)).isEmpty, "there it waits like any other")
  }

  /// What the preview server knows ahead: at rest, one question at a time for many pictures. What it did not know waits
  /// like a job that failed, and nothing is asked where pictures wait for a tap.
  @Test func theServerIsAskedInBatchesAtRest() {
    var scheduler = ResolveScheduler()
    let pictures = (0..<60).map { "https://example.com/\($0).png" }
    let window = ResolveScheduler.Input.window(visible: [], ahead: pictures.map(ResolveJob.facts))
    _ = scheduler.handle(.moving(true), now: now)
    #expect(scheduler.handle(window, now: now).isEmpty)
    let first = Array(pictures.prefix(50))
    #expect(scheduler.handle(.moving(false), now: now) == [.lookUpFacts(first)])
    #expect(scheduler.handle(window, now: now).isEmpty)
    let rest = Array(pictures.suffix(10))
    #expect(scheduler.handle(.factsFinished(first, found: Set(first.dropLast())), now: now) == [.lookUpFacts(rest)])
    #expect(scheduler.handle(.factsFinished(rest, found: Set(rest)), now: now).isEmpty)
    let unknown = ResolveScheduler.Input.window(visible: [], ahead: [.facts(pictures[49])])
    #expect(scheduler.handle(unknown, now: now + .seconds(299)).isEmpty)
    #expect(scheduler.handle(unknown, now: now + .seconds(300)) == [.lookUpFacts([pictures[49]])])
    var waiting = ResolveScheduler()
    _ = waiting.handle(.mobileData(true), now: now)
    #expect(waiting.handle(window, now: now).isEmpty)
  }
}
