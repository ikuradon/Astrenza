import Compose
import DirectMessages
import Foundation
import NostrKit
import RelayCore
import RelayPool
import Resolvers
import StoreCore
import Sync
import SyncCore
import TimelineSources

/// A relay asks who is reading, with the sync it asked on: a restart's new sync counts its questions from the start
/// again, so an answer given late must not reach that one.
struct RelayQuestion: Identifiable {
  let question: AuthQuestion
  let sync: any AccountSync
  var id: AuthQuestionID { question.id }

  var relayName: String { question.relay.shownHost }

  func answer(_ answer: AuthAnswer) async { await sync.answerAuth(question.id, answer) }

  /// The buttons under it, each with the answer it gives.
  var choices: [Choice] {
    [
      Choice(
        question: self, answer: .deny, title: "Don't allow", hint: "Posts only this relay has are not shown"),
      Choice(question: self, answer: .allow, title: "Allow", hint: "Tells the relay which account is reading"),
    ]
  }

  struct Choice: Identifiable {
    fileprivate let question: RelayQuestion
    fileprivate let answer: AuthAnswer
    let title: LocalizedStringResource
    let hint: LocalizedStringResource
    var id: String { answer.rawValue }

    func take() async { await question.answer(answer) }
  }
}

extension AccountSession {
  /// What every pull of its lists takes from the app.
  var pullHost: PullHost {
    PullHost(wait: backend.pullWait) { [weak self] in self?.state.paused == .networkPathDown }
  }

  /// Looks the account up once more: no relay answered before.
  func discoverAgain() async { await sync.discover() }

  func mentionMarks() throws -> any MentionMarkStore { try backend.mentionMarks(for: account) }

  func messageBox() throws -> MessageBox { try backend.messageBox(for: account) }

  /// How many events held no message that could be shown, by why, for the diagnostics.
  func messageProblems() async -> [MessageProblem: Int] {
    guard let box = try? messageBox() else { return [:] }
    return await Task.detached { (try? box.problems()) ?? [:] }.value
  }
}

/// What the Home timeline reads for one home sync (`AccountSession.timelineInputs()`).
struct ProfileTimelineInputs: Sendable {
  let sync: any AccountSync
  let events: AsyncStream<[Event]>
  let store: any EventStore & Sendable
  /// The profile's resolvers; nil: the header and the rows show stored profiles only.
  var resolvers: Resolvers?
}

struct HomeTimelineInputs: Sendable {
  /// The sync whose stored events `events` lists: a pull asks with this one, whose mark of what is stored by then is in
  /// `events`, also while a restart's new sync waits for its discovery.
  let sync: any TimelinePosts
  /// `nil`: anybody's posts with the timeline's hashtag.
  let authors: [PublicKey]?
  let events: AsyncStream<[Event]>
  /// The refresh marks the sync sent before `events` (`StoredEvents.marksBefore`).
  let marksBefore: Int
  let store: any EventStore & Sendable
  /// Where the account's reading position is kept (UX-2).
  let positions: any HomePositionStore
  /// The run's resolvers (decision 0002, "Resolvers"); nil: rows show stored profiles only.
  var resolvers: Resolvers?
}
