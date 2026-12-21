import RelayPool
import Testing

@testable import Astrenza

/// Waits until the condition holds, checking it again each time the other ready tasks had their turn (the models hop
/// through tasks on the main actor and the fakes' actors). It has no deadline, so how fast the machine runs decides
/// nothing; a condition that never holds runs into the suite's `hangCap`. Only for a condition that, once it holds,
/// keeps holding until the test acts again.
@MainActor
func eventually(
  _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
  while !(await condition()) {
    if Task.isCancelled {
      Issue.record("the test was stopped before the condition held", sourceLocation: sourceLocation)
      return
    }
    await Task.yield()
  }
}

/// Names the task that runs the caller, the same across actor hops. A task-local value would not do: a `Task {}` made
/// inside the task inherits it, so a call from that other task would look like the caller's own.
func currentTaskID() -> Int {
  withUnsafeCurrentTask { $0?.hashValue } ?? 0
}

extension Trait where Self == TimeLimitTrait {
  /// Stops a test that hangs; it never decides a result that ends. Generous, because the limit counts from the start
  /// of the run, waiting for a thread or the main actor included, so a tighter cap fails on runner speed.
  static var hangCap: Self { .timeLimit(.minutes(20)) }
}

extension NetworkPathStatus {
  static let wifi = NetworkPathStatus(available: true, interfaces: ["wifi"])
  static let cellular = NetworkPathStatus(available: true, interfaces: ["cellular"], isExpensive: true)
  static let lowData = NetworkPathStatus(available: true, interfaces: ["wifi"], isConstrained: true)
}
