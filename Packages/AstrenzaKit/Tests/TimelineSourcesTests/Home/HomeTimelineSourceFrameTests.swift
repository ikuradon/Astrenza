import HomeTimeline
import NostrKit
import Testing

@testable import TimelineSources

/// The source ticks on its host's frames (`HomeSourceHost.frames`), as on the display link in the app: nothing applies
/// before `start()`, each frame ticks the source once at that frame's time, in the order the frames come, and no frame
/// ticks it after `stop()`. Until its first frame, the source's time is the host's clock.
@MainActor @Suite(.hangCap)
struct HomeTimelineSourceFrameTests {
  let alice = HomeFixtures.key(1)

  @Test func eachFrameTicksTheSourceOnceAtItsTimeBetweenStartAndStop() {
    let frames = ManualFrameDriver()
    let source = HomeTimelineSource(
      authors: [alice], diagnosticsName: "home", rowCap: HomeMaterializer.defaultRowCap, mutant: nil,
      host: .manual(frames, now: 5))
    let batches = BatchTimes()
    source.addApplyObserver { batches.times.append($0.time) }
    source.start([HomeFixtures.event(alice, 100)], cut: false)
    #expect(source.currentTime == 5, "the host's clock until the first frame")

    frames.fire(at: 6)
    #expect(batches.times.isEmpty, "a frame before start() ticks nothing")
    source.start()
    #expect(frames.calls == ["start"])
    frames.fire(at: 7)
    #expect(batches.times == [7], "the first page applies in the first frame, at its time")
    #expect(source.currentTime == 7)

    source.receive([HomeFixtures.event(alice, 200)])
    #expect(batches.times == [7], "a change waits for the next frame")
    frames.fire(at: 7.5)
    frames.fire(at: 8)
    #expect(batches.times == [7, 7.5], "one batch per frame with changes, at its frame's time")
    #expect(source.currentTime == 8, "a frame without changes still ticks")

    source.stop()
    #expect(frames.calls == ["start", "stop"])
    source.receive([HomeFixtures.event(alice, 300)])
    frames.fire(at: 9)
    #expect(batches.times == [7, 7.5], "no frame ticks a stopped source")
    #expect(source.currentTime == 8)
    #expect(source.rowIDs.count == 2)
  }
}

/// The times of the batches a source applied.
@MainActor
private final class BatchTimes {
  var times: [Double] = []
}
