import QuartzCore

/// `CADisplayLink` needs an Objective-C target; this one forwards to a closure.
@MainActor
final class DisplayLinkTarget: NSObject {
  private let handler: @MainActor (CADisplayLink) -> Void

  init(handler: @escaping @MainActor (CADisplayLink) -> Void) {
    self.handler = handler
  }

  @objc func step(_ link: CADisplayLink) {
    handler(link)
  }
}
