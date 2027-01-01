#if DEBUG
  import Foundation
  import ObjectiveC
  import QuartzCore

  /// Keeps XCTest's count of the running animations right, on the fixture account alone.
  ///
  /// Around every step a UI test waits until no animation of UIKit's runs, for a minute at most, and it knows that from
  /// counting how many began and ended. iOS 27.3 now and then says that one begins which runs already or is over, if
  /// its layer goes at that moment, as the edges of a sheet do while the keyboard comes back. That one was counted from
  /// then on, and every step waited its minute, though nothing moved. An animation that runs without end still counts,
  /// and is still waited for.
  enum FixtureAnimations {
    private typealias Began = @convention(c) (NSObject, Selector, CAAnimation?) -> Void
    private typealias Ended = @convention(c) (NSObject, Selector, CAAnimation?, Bool) -> Void

    private enum Phase { case runs, isOver }

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// Before the app has a window, so that it sees the first one begin.
    static func countOnce() {
      guard let state = NSClassFromString("UIViewAnimationState") else { return }
      let began = #selector(CAAnimationDelegate.animationDidStart(_:))
      let ended = #selector(CAAnimationDelegate.animationDidStop(_:finished:))
      guard let begin = class_getInstanceMethod(state, began), let end = class_getInstanceMethod(state, ended) else {
        return
      }
      let begins = unsafeBitCast(method_getImplementation(begin), to: Began.self)
      let ends = unsafeBitCast(method_getImplementation(end), to: Ended.self)
      let whenBegun: @convention(block) (NSObject, CAAnimation?) -> Void = { state, animation in
        if let animation, isCounted(animation) {
          // It may be counted only after this.
          if phase(of: animation, for: state) != nil {
            DispatchQueue.main.async { count("animationDidStop") }
          } else {
            set(.runs, of: animation, for: state)
          }
        }
        begins(state, began, animation)
      }
      let whenEnded: @convention(block) (NSObject, CAAnimation?, Bool) -> Void = { state, animation, isFinished in
        if let animation, isCounted(animation) {
          if phase(of: animation, for: state) != .runs { count("animationDidStart") }
          set(.isOver, of: animation, for: state)
        }
        ends(state, ended, animation, isFinished)
      }
      method_setImplementation(begin, imp_implementationWithBlock(whenBegun))
      method_setImplementation(end, imp_implementationWithBlock(whenEnded))
    }

    /// What stands still is not.
    private static func isCounted(_ animation: CAAnimation) -> Bool { animation.speed != 0 }

    /// Nil before it begins. `state`: the block of animations that is told. It tells the one around it, and XCTest counts
    /// that as well.
    private static func phase(of animation: CAAnimation, for state: NSObject) -> Phase? {
      (objc_getAssociatedObject(animation, &key) as? [ObjectIdentifier: Phase])?[ObjectIdentifier(state)]
    }

    private static func set(_ phase: Phase, of animation: CAAnimation, for state: NSObject) {
      var phases = objc_getAssociatedObject(animation, &key) as? [ObjectIdentifier: Phase] ?? [:]
      phases[ObjectIdentifier(state)] = phase
      objc_setAssociatedObject(animation, &key, phases, .OBJC_ASSOCIATION_RETAIN)
    }

    /// Without a UI test there is no such class.
    private static func count(_ change: String) {
      let counter: AnyObject? = NSClassFromString("XCTAnimationsIdleNotifier")
      _ = counter?.perform(NSSelectorFromString(change))
    }
  }
#endif
