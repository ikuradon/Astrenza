import XCTest

/// Smoothness during scripted swipes while late resolves, top inserts and a gap load are active
/// (plan 4.5 d; the gap load, and one growth per drag, are enqueued while a finger is on the list, so the momentum
/// hold does not defer them to the stop, and the test requires that they apply while the list scrolls). Reports the mutation breakdown
/// (all, and while scrolling), and `XCTOSSignpostMetric.scrollingAndDecelerationMetric` and the app's
/// display-link hitch estimate. The 5 ms/s limit is asserted only on a device; on the simulator this
/// is a smoke check that reports the numbers.
final class TimelineSmoothnessUITests: XCTestCase {
  @MainActor
  func testScrollingSmoothness() throws {
    let implementation = SpikeEnvironment.value("TIMELINE_IMPL") ?? "naive"
    let driver = SpikeProbeDriver(arguments: [
      "-TimelineImplementation", implementation, "-TimelineSoak", "YES", "-TimelineSeeds", "1",
    ])
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-soak-\(implementation)"])
    _ = try driver.run(until: ["soaking"], timeout: 60)
    let app = driver.app
    let options = XCTMeasureOptions()
    options.iterationCount = 3
    measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
      MainActor.assumeIsolated {
        app.swipeUp(velocity: .fast)
        app.swipeUp(velocity: .fast)
        app.swipeDown(velocity: .fast)
      }
    }
    Thread.sleep(forTimeInterval: 1.5)
    let status = try XCTUnwrap(driver.status())
    driver.attachStatus(to: self, name: "soak-\(implementation)-status.json")
    let message =
      "in-process hitch estimate \(String(format: "%.2f", status.hitchMillisecondsPerSecond)) ms/s over "
      + "\(String(format: "%.1f", status.hitchMeasuredSeconds)) s of scrolling (\(implementation))"
    print(message)
    let total = status.soakMutations ?? [:]
    let mutations = status.soakMutationsWhileScrolling ?? [:]
    print(
      "mutations applied: \(total.sorted { $0.key < $1.key }); while scrolling: \(mutations.sorted { $0.key < $1.key })"
    )
    print(
      "gap load while scrolling: \(mutations["gapLoads", default: 0] > 0), growth while scrolling: "
        + "\(mutations["heightChanges", default: 0] > 0) (\(implementation))")
    // Full scrolling participation: growth, top inserts and the gap load all applied while the list
    // scrolled, and the gap load only then.
    XCTAssertGreaterThan(status.hitchMeasuredSeconds, 0, "no scrolling was measured")
    XCTAssertGreaterThan(mutations["heightChanges", default: 0], 0, "no growth was applied while the list scrolled")
    XCTAssertGreaterThan(mutations["inserted", default: 0], 0, "no top insert was applied while the list scrolled")
    XCTAssertGreaterThan(mutations["gapLoads", default: 0], 0, "no gap load was applied while the list scrolled")
    XCTAssertEqual(
      mutations["gapLoads", default: 0], total["gapLoads", default: 0], "a gap load was applied while not scrolling")
    #if !targetEnvironment(simulator)
      XCTAssertLessThan(status.hitchMillisecondsPerSecond, 5, message)
    #endif
  }
}
