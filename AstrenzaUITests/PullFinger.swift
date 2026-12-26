import XCTest

/// A finger that pulls a list, holds it at several places, both ways, and is lifted at the last one. XCTest's own calls
/// draw one way and lift; this asks for the path of a finger that they are made of, by name.
@MainActor
struct PullFinger {
  /// One place on the way.
  struct Stop {
    /// How far below its place the list's first row stands there, in points.
    let open: CGFloat
    let name: String
  }

  /// How long it takes from one place to the next, and stays there, in seconds.
  private static let (way, stay) = (0.4, 1.2)

  let app: XCUIApplication

  /// Calls `look` at every stop while the finger holds the list there, and returns once it was lifted.
  func pull(through stops: [Stop], look: (Stop) -> Void) throws {
    let height = app.frame.height
    let start = CGPoint(x: app.frame.width * 0.6, y: height * 0.4)
    let path = try Self.make("XCPointerEventPath", "initForTouchAtPoint:offset:") { made, call, code in
      unsafeBitCast(code, to: (@convention(c) (NSObject, Selector, CGPoint, Double) -> Unmanaged<NSObject>).self)(
        made, call, start, 0)
    }
    let move = NSSelectorFromString("moveToPoint:atOffset:")
    let moves = unsafeBitCast(
      path.method(for: move), to: (@convention(c) (NSObject, Selector, CGPoint, Double) -> Void).self)
    var time = 0.05
    for stop in stops {
      let to = Self.way(to: stop.open, height: height)
      // It creeps over the last point. At rest the way before would count when it is lifted, and the list would glide.
      moves(path, move, CGPoint(x: start.x, y: start.y + to + 1), time + Self.way)
      moves(path, move, CGPoint(x: start.x, y: start.y + to), time + Self.way + Self.stay)
      time += Self.way + Self.stay
    }
    let lift = NSSelectorFromString("liftUpAtOffset:")
    unsafeBitCast(path.method(for: lift), to: (@convention(c) (NSObject, Selector, Double) -> Void).self)(
      path, lift, time + 0.02)

    let record = try Self.make("XCSynthesizedEventRecord", "initWithName:interfaceOrientation:") { made, call, code in
      unsafeBitCast(code, to: (@convention(c) (NSObject, Selector, NSString, Int) -> Unmanaged<NSObject>).self)(
        made, call, "pull", 1)
    }
    record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
    let device = XCUIDevice.shared
    let synthesizer = try XCTUnwrap(
      device.perform(NSSelectorFromString("eventSynthesizer"))?.takeUnretainedValue() as? NSObject)
    let lifted = XCTestExpectation(description: "the finger is lifted")
    let done: @convention(block) (Bool, NSError?) -> Void = { _, _ in lifted.fulfill() }
    let began = Date()
    synthesizer.perform(NSSelectorFromString("synthesizeEvent:completion:"), with: record, with: done)
    for (number, stop) in stops.enumerated() {
      let held = 0.05 + Double(number) * (Self.way + Self.stay) + Self.way + 0.4
      RunLoop.main.run(until: began.addingTimeInterval(held))
      look(stop)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [lifted], timeout: 20), .completed)
  }

  /// How far a finger goes to pull a list of this height so far: UIKit lets it follow less and less. The first 10 points
  /// only begin the pan.
  private static func way(to open: CGFloat, height: CGFloat) -> CGFloat {
    open <= 0 ? 0 : 10 + height / 0.55 * (1 / (1 - open / height) - 1)
  }

  private static func make(
    _ name: String, _ call: String, with start: (NSObject, Selector, IMP) -> Unmanaged<NSObject>
  ) throws -> NSObject {
    let type = try XCTUnwrap(NSClassFromString(name) as? NSObject.Type, name)
    let made = try XCTUnwrap(type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject, name)
    let selector = NSSelectorFromString(call)
    let code = try XCTUnwrap(made.responds(to: selector) ? made.method(for: selector) : nil, call)
    return start(made, selector, code).takeRetainedValue()
  }
}
