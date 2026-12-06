import XCTest

/// Smoothness during scripted swipes while late resolves, top inserts and a gap load are active
/// (plan 4.5 d). Reports `XCTOSSignpostMetric.scrollingAndDecelerationMetric` and the app's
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
    XCTAssertGreaterThan(status.hitchMeasuredSeconds, 0, "no scrolling was measured")
    #if !targetEnvironment(simulator)
      XCTAssertLessThan(status.hitchMillisecondsPerSecond, 5, message)
    #endif
  }
}
