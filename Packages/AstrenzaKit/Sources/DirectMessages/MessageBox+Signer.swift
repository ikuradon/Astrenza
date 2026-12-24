import Compose
import NostrCrypto
import NostrKit
import SignerCore
import Store

/// How far a remote signer got with the messages.
public struct SignerReading: Hashable, Sendable {
  public enum Stop: String, Codable, Sendable {
    case refused, silent
  }

  /// It is not asked any more until the user wants it (`MessageBox.askSignerAgain`).
  public let stopped: Stop?
  /// What it said last to a question it did not answer, since this box was made.
  public let failure: SignerFailure?
  /// The messages it was asked about and did not open.
  public let left: Int
}

/// What is remembered of the questions to a signer until the box is gone.
struct SignerQuestions {
  /// So many in a row without an answer that opens anything, and nothing more is asked: its user may be asked about
  /// every single one.
  static let limit = 3

  /// In a row.
  var misses = 0
  /// Events it said nothing about: asked about again at the next launch.
  var silent: Set<EventID> = []
  /// Events it did not open before and is asked about once more.
  var again: Set<EventID> = []
  var failure: SignerFailure?
}

// Opening what came with a signer that is somewhere else (docs/spec.md, "Direct messages"): one question after the
// other, and none it said no to, until the user wants it.
extension MessageBox {
  public var reading: SignerReading {
    SignerReading(
      stopped: marks.stopped, failure: questions.failure, left: refused.union(questions.silent).count)
  }

  private var refused: Set<EventID> { Set((marks.refused ?? []).compactMap(EventID.init(hex:))) }

  /// The user wants the signer asked again: about what it did not open too.
  public func askSignerAgain() throws {
    let refused = refused
    marks.stopped = nil
    try save()
    questions = SignerQuestions(again: refused)
  }

  /// Asks about the newest event that is left. False: about none.
  func askNext(_ cipher: any AccountSigner) async throws -> Bool {
    guard marks.stopped == nil, let event = try nextToAsk() else { return false }
    do {
      let message: Result<DirectMessage, MessageProblem>
      do { message = .success(try await self.message(in: event, by: cipher)) } catch let problem as MessageProblem {
        message = .failure(problem)
      }
      try takeIn([(event.id, message)])
      questions.misses = 0
      questions.failure = nil
      questions.silent.remove(event.id)
      questions.again.remove(event.id)
    } catch let failure as SignerFailure {
      try missed(event.id, failure)
    }
    return true
  }

  private func nextToAsk() throws -> Event? {
    let passed = refused.union(questions.silent).subtracting(questions.again)
    return try store.unopenedMessages(account: account, limit: passed.count + 1).first { !passed.contains($0.id) }
  }

  private func missed(_ event: EventID, _ failure: SignerFailure) throws {
    let stop: SignerReading.Stop
    switch failure {
    // Nobody was asked, so it says nothing about the message.
    case .unreachable, .notRunning, .ended: throw failure
    case .silent, .notTaken: stop = .silent
    case .tooLong, .refused, .addressNotTaken, .notListed, .declined, .unusablePage, .wrongAnswer, .otherAccount:
      stop = .refused
    }
    questions.failure = failure
    let before = marks
    if stop == .refused {
      marks.refused = Set(marks.refused ?? []).union([event.hex]).sorted()
    } else {
      questions.silent.insert(event)
    }
    let wasAskedAgain = questions.again.remove(event) != nil
    // Its length was in the way, not the signer.
    if failure != .tooLong { questions.misses += 1 }
    if questions.misses >= SignerQuestions.limit {
      questions.misses = 0
      // Those it said no to before must not keep it from the others.
      if wasAskedAgain { questions.again = [] } else { marks.stopped = stop }
    }
    do { try save() } catch {
      marks = before
      throw error
    }
  }
}
