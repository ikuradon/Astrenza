import HomeTimeline
import NostrKit
import StoreCore

/// What new rules ask of the store: verdicts on the notes a list holds, which keeps no events, and at a pull to refresh
/// the posts it left out that may come back.
public struct HomeMuteRequest: Sendable {
  public let rules: MuteRules
  let held: [EventID]
  let hidden: [EventID]
  /// The list shows muted posts as one line, so every hidden post comes back.
  let returnsMuted: Bool
}

public struct HomeMuteAnswer: Sendable {
  /// The muted ones among the notes judged, and what came back.
  var muted: Set<EventID> = []
  var judged: Set<EventID> = []
  /// The hidden posts that come back, with their context.
  var returning: [Event] = []
  var context: [Event] = []
  /// What looks like spam among them, in a list that folds it.
  var spam: [EventID: SpamSigns] = [:]
}

extension HomeStoreReads {
  /// `mentions`: the list is Mentions, whose reposts and reactions are about the account's posts.
  static func judge(
    _ request: HomeMuteRequest, in store: any EventStore, mentions: Bool = false, spam: SpamRules? = nil
  ) throws -> HomeMuteAnswer {
    var answer = HomeMuteAnswer(judged: Set(request.held + request.hidden))
    let held = try store.events(matching: Filter(ids: request.held))
    let hidden = request.hidden.isEmpty ? [] : try store.events(matching: Filter(ids: request.hidden))
    let context = try context(for: hidden, in: store, activity: mentions) { _ in false }
    let events = held + hidden + context
    answer.muted = mentions ? request.rules.muted(amongMentions: events) : request.rules.muted(among: events)
    answer.judged.formUnion(context.map(\.id))
    answer.spam = spam?.signs(in: held + hidden) ?? [:]
    answer.returning = hidden.filter { event in
      let target = event.kind == 6 ? Repost(event: event)?.target?.id : nil
      return request.returnsMuted
        || !answer.muted.contains(event.id) && !(target.map(answer.muted.contains) ?? false)
    }
    if !answer.returning.isEmpty { answer.context = context }
    return answer
  }
}
