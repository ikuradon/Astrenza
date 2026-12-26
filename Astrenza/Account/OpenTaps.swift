/// The taps of an account being carried out, for the moment it is left: nothing new begins then, and what began ends
/// first, or a heart tapped just before a switch would be lost with the sync it was given to.
@MainActor
final class OpenTaps {
  private var underWay = 0
  private(set) var isClosed = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func carryOut<Value>(_ tap: () async throws(WriteProblem) -> Value) async throws(WriteProblem) -> Value {
    guard !isClosed else { throw .notReady }
    underWay += 1
    defer { ended() }
    return try await tap()
  }

  /// Work a tap under way sets off, which goes on after it as a part of it.
  func goOn(_ work: @escaping @MainActor () async -> Void) {
    underWay += 1
    Task {
      await work()
      ended()
    }
  }

  /// Returns once every tap under way has ended.
  func close() async {
    isClosed = true
    guard underWay > 0 else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func ended() {
    underWay -= 1
    guard underWay == 0 else { return }
    for waiter in waiting { waiter.resume() }
    waiting = []
  }
}
