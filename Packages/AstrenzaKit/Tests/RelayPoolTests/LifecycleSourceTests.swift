import Foundation
import Testing

@testable import RelayPool

/// The lifecycle source on a private notification center (the M2b-3 review's R4): changes arrive in posting order,
/// including those posted right after the stream was made.
@Suite(.timeLimit(.minutes(1)))
struct LifecycleSourceTests {
  static let background = Notification.Name("synthetic.lifecycle.background")
  static let foreground = Notification.Name("synthetic.lifecycle.foreground")

  @MainActor
  @Test func changesArriveInPostingOrderFromTheFirstOne() async {
    let center = NotificationCenter()
    let source = NotificationLifecycleSource(center: center, background: Self.background, foreground: Self.foreground)
    let stream = source.foregroundChanges()
    // Posted at once, before anything reads the stream: a background and its foreground must not swap.
    for _ in 0..<50 {
      center.post(name: Self.background, object: nil)
      center.post(name: Self.foreground, object: nil)
    }
    var received: [Bool] = []
    for await value in stream {
      received.append(value)
      if received.count == 100 { break }
    }
    let expected = (0..<50).flatMap { _ in [false, true] }
    #expect(received == expected)
  }
}
