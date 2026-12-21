import Testing

extension Trait where Self == TimeLimitTrait {
  /// Stops a test that hangs; it never decides a result that ends. Generous, because the limit counts from the start
  /// of the run, waiting for a thread or the main actor included, so a tighter cap fails on runner speed.
  static var hangCap: Self { .timeLimit(.minutes(20)) }
}
