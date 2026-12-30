import Synchronization

/// Resumes a continuation with the first answer it is given and ignores the rest (an answer may come before the
/// continuation is there, from a cancellation).
final class FirstAnswer<Value: Sendable>: Sendable {
  private struct State {
    var continuation: CheckedContinuation<Value, Never>?
    var answer: Value?
    var resumed = false
  }

  private let state = Mutex(State())

  func start(_ continuation: CheckedContinuation<Value, Never>) {
    let early: Value? = state.withLock { state in
      guard !state.resumed else { return nil }
      if let answer = state.answer {
        state.resumed = true
        return answer
      }
      state.continuation = continuation
      return nil
    }
    if let early { continuation.resume(returning: early) }
  }

  func answer(_ value: Value) {
    let continuation: CheckedContinuation<Value, Never>? = state.withLock { state in
      guard !state.resumed, state.answer == nil else { return nil }
      guard let continuation = state.continuation else {
        state.answer = value
        return nil
      }
      state.resumed = true
      state.continuation = nil
      return continuation
    }
    continuation?.resume(returning: value)
  }
}
