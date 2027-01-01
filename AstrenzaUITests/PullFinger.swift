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
    var (moves, time): ([(CGPoint, Double)], Double) = ([], 0.05)
    for stop in stops {
      let to = Self.way(to: stop.open, height: height)
      // It creeps over the last point. At rest the way before would count when it is lifted, and the list would glide.
      moves.append((CGPoint(x: start.x, y: start.y + to + 1), time + Self.way))
      moves.append((CGPoint(x: start.x, y: start.y + to), time + Self.way + Self.stay))
      time += Self.way + Self.stay
    }
    let lifted = try Self.draw(from: start, through: moves, lift: time + 0.02)
    let began = Date()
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

  /// A finger that comes in over the left edge, goes across the screen ever faster and leaves it like that: back a page in
  /// a browser. What XCTest's own calls draw goes at one speed, and then the page slides back, in Safari too.
  func flickFromEdge() throws {
    let y = app.frame.height * 0.6
    let moves: [(CGPoint, Double)] = [(60, 0.1), (160, 0.16), (300, 0.22), (390, 0.28)].map {
      (CGPoint(x: $0, y: y), $1)
    }
    let lifted = try Self.draw(from: CGPoint(x: 1, y: y), through: moves, lift: 0.285)
    XCTAssertEqual(XCTWaiter.wait(for: [lifted], timeout: 20), .completed)
  }

  /// Puts a finger down at `start`, moves it to each place by its time and lifts it, all in seconds from now. Fulfilled
  /// once it is lifted.
  private static func draw(
    from start: CGPoint, through moves: [(CGPoint, Double)], lift: Double
  ) throws -> XCTestExpectation {
    let path = try make("XCPointerEventPath", "initForTouchAtPoint:offset:") { made, call, code in
      unsafeBitCast(code, to: (@convention(c) (NSObject, Selector, CGPoint, Double) -> Unmanaged<NSObject>).self)(
        made, call, start, 0)
    }
    let move = NSSelectorFromString("moveToPoint:atOffset:")
    let moveTo = unsafeBitCast(
      path.method(for: move), to: (@convention(c) (NSObject, Selector, CGPoint, Double) -> Void).self)
    for (place, time) in moves { moveTo(path, move, place, time) }
    let up = NSSelectorFromString("liftUpAtOffset:")
    unsafeBitCast(path.method(for: up), to: (@convention(c) (NSObject, Selector, Double) -> Void).self)(path, up, lift)

    let record = try make("XCSynthesizedEventRecord", "initWithName:interfaceOrientation:") { made, call, code in
      unsafeBitCast(code, to: (@convention(c) (NSObject, Selector, NSString, Int) -> Unmanaged<NSObject>).self)(
        made, call, "finger", 1)
    }
    record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
    let synthesizer = try XCTUnwrap(
      XCUIDevice.shared.perform(NSSelectorFromString("eventSynthesizer"))?.takeUnretainedValue() as? NSObject)
    let lifted = XCTestExpectation(description: "the finger is lifted")
    let done: @convention(block) (Bool, NSError?) -> Void = { _, _ in lifted.fulfill() }
    synthesizer.perform(NSSelectorFromString("synthesizeEvent:completion:"), with: record, with: done)
    return lifted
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
