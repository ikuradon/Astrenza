import Observation
import SyncCore

/// What the pulls, and whatever else of a list waits, take from the app: its clock, and whether there is a network now.
public struct PullHost: Sendable {
  /// Returns after that long, or at once when its task is cancelled.
  public let wait: @Sendable (Duration) async -> Void
  let isOffline: @MainActor @Sendable () -> Bool

  public init(
    wait: @escaping @Sendable (Duration) async -> Void = PullHost.sleep,
    isOffline: @escaping @MainActor @Sendable () -> Bool = { false }
  ) {
    self.wait = wait
    self.isOffline = isOffline
  }

  public static let sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
}

/// One question to several relays under the pull's rule (`PullRule`): whoever asks says what it hears, and learns when
/// it is over. The relays that did not answer by then are not cut off here.
@MainActor
public final class PullRound {
  private var rule: PullRule
  private let host: PullHost
  /// Told whom it waits for.
  private let relays: RelayWait?
  private var timer: Task<Void, Never>?
  private var waiting: [CheckedContinuation<PullRule.Answer, Never>] = []

  /// `isPull`: false for a question nobody pulled for.
  public init(_ host: PullHost, isPull: Bool = true, telling relays: RelayWait? = nil) {
    (self.host, self.relays) = (host, relays)
    rule = PullRule(isPull: isPull)
    hear(.began)
    guard isPull, answer == nil else { return }
    Task { [weak self] in
      await host.wait(PullRule.Times.least)
      self?.hear(.seen)
    }
  }

  /// Set once it is over.
  public var answer: PullRule.Answer? { rule.answer }

  public func hear(_ input: PullRule.Input) {
    if let wait = rule.handle(input, isOffline: host.isOffline()) {
      timer?.cancel()
      timer = Task { [weak self, host] in
        await host.wait(wait)
        if !Task.isCancelled { self?.hear(.timeIsUp) }
      }
    }
    guard let answer = rule.answer else { return }
    timer?.cancel()
    timer = nil
    let waited = waiting
    waiting = []
    for continuation in waited { continuation.resume(returning: answer) }
  }

  /// These relays have answered so far.
  public func tell(_ answers: RelayAnswers) {
    if answer == nil { relays?.hear(answers) }
  }

  /// Another relay answered: these have so far.
  public func hear(_ answers: RelayAnswers) {
    tell(answers)
    hear(.answered)
  }

  /// Returns once it is over.
  @discardableResult
  public func over() async -> PullRule.Answer {
    if let answer { return answer }
    return await withCheckedContinuation { waiting.append($0) }
  }
}

/// The pulls of one list, and what the last one came to, said over the list for a moment.
@MainActor @Observable
public final class ListPulls {
  /// What the list says now.
  public private(set) var said: PullResult?
  /// Whom the pull waits for that runs.
  @ObservationIgnored public let relays = RelayWait()
  /// Whom the list waits for as long as it has no post.
  @ObservationIgnored public let first = RelayWait()
  @ObservationIgnored private let host: PullHost
  @ObservationIgnored private var fading: Task<Void, Never>?

  public init(_ host: PullHost) { self.host = host }

  /// A pull begins.
  public func begin() -> PullRound {
    say(nil)
    relays.end()
    return PullRound(host, telling: relays)
  }

  /// It ended, and what it brought shows. `hasNew`: something the reader can see is new.
  public func end(_ answer: PullRule.Answer, hasNew: Bool) {
    relays.end()
    say(PullResult(answer, hasNew: hasNew))
  }

  private func say(_ result: PullResult?) {
    fading?.cancel()
    said = result
    guard let result else { return }
    fading = Task { [weak self, host] in
      await host.wait(result.shown)
      if !Task.isCancelled { self?.said = nil }
    }
  }
}
