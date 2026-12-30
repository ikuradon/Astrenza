/// How much of a load's body is there: what comes down, or for an upload what went up.
public enum LoadProgress {
  /// Told the part of the whole, up to 1, a few times at most, from whatever thread the load runs on.
  public typealias Listener = @Sendable (Double) -> Void

  /// Who hears of the loads of this task. A value of the task: between whoever waits and the loader lie the picture
  /// cache, the route to a preview server and the sign-in there, which have nothing to do with it.
  @TaskLocal static var listener: Listener?

  /// Tells `listener` of the loads that `work` runs. Of one whose length the server does not say it hears nothing.
  public static func tell<Value: Sendable, Failure: Error>(
    _ listener: @escaping Listener, isolation: isolated (any Actor)? = #isolation,
    of work: () async throws(Failure) -> Value
  ) async throws(Failure) -> Value {
    let result: Result<Value, Failure> = await $listener.withValue(listener) {
      do throws(Failure) { return .success(try await work()) } catch { return .failure(error) }
    }
    return try result.get()
  }

  /// For what stands in for the loader in a fixture.
  public static func went(_ part: Double) { listener?(part) }

  /// How many times at most a load tells of itself: more than a planet's orbit has dots.
  static let steps = 24
}

/// Tells of one body as it comes.
struct ArrivingBody {
  private let listener: LoadProgress.Listener?
  private let length: Int64
  private var step: Int64 = 0
  private var next: Int64 = .max

  /// `length`: as the server says, or less than 1. `isEncoded`: then it is not the length of what is read.
  init(_ length: Int64, isEncoded: Bool) {
    listener = length > 0 && !isEncoded ? LoadProgress.listener : nil
    self.length = length
    if listener != nil { next = Self.bytes(1, of: length) }
  }

  private static func bytes(_ step: Int64, of length: Int64) -> Int64 {
    // Rounded up: a step is told once it is whole.
    (step * length + Int64(LoadProgress.steps) - 1) / Int64(LoadProgress.steps)
  }

  /// `count` bytes are there.
  mutating func came(_ count: Int) {
    guard count >= next else { return }
    while next <= count, step < LoadProgress.steps {
      step += 1
      next = step == LoadProgress.steps ? .max : Self.bytes(step + 1, of: length)
    }
    listener?(Double(step) / Double(LoadProgress.steps))
  }
}
