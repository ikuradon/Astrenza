import Compose
import NostrKit
import Observation
import RelayCore
import StoreCore
import Sync

/// How a post went out (docs/spec.md, "How a post went out").
struct PostDelivery: Hashable {
  enum Stage: Hashable {
    /// It is being sent.
    case underWay
    /// Every relay took it a moment ago.
    case arrived
    /// Over, or tried again for days with the relays that did not answer.
    case ended
  }

  var relays: [OutboxRelay]
  var stage: Stage

  var taken: Int { relays.count { $0.progress == .taken } }
  var share: Double { relays.isEmpty ? 0 : Double(taken) / Double(relays.count) }
}

/// What the rows' menu buttons show of it, for the account's posts and those it sent on. A list of its own, which only
/// those buttons read: a relay's answer draws no row again.
@MainActor @Observable
final class PostDeliveries {
  private(set) var posts: [EventID: PostDelivery] = [:]
  /// How long the check stands.
  @ObservationIgnored private let moment: Duration
  @ObservationIgnored private var outbox: [EventID: OutboxItem] = [:]
  @ObservationIgnored private var deliveries: [EventID: Delivery] = [:]

  init(moment: Duration = .seconds(1.5)) { self.moment = moment }

  /// The sync's state changes several times a second, seldom in this. A message is no post of a list.
  func follow(_ outbox: [EventID: OutboxItem], _ deliveries: [EventID: Delivery]) {
    guard outbox != self.outbox || deliveries != self.deliveries else { return }
    (self.outbox, self.deliveries) = (outbox, deliveries)
    var new = deliveries.mapValues { PostDelivery(relays: $0.relays, stage: .ended) }
    for (id, item) in outbox where item.kind != GiftWrap.kind {
      new[id] = PostDelivery(relays: item.relays, stage: item.isUnderWay ? .underWay : .ended)
    }
    for (id, before) in posts where before.stage != .ended {
      guard let now = new[id], now.stage == .ended, now.taken == now.relays.count else { continue }
      new[id]?.stage = .arrived
      if before.stage == .underWay { endMoment(of: id) }
    }
    if new != posts { posts = new }
  }

  private func endMoment(of id: EventID) {
    Task { [weak self, moment] in
      try? await Task.sleep(for: moment)
      if self?.posts[id]?.stage == .arrived { self?.posts[id]?.stage = .ended }
    }
  }
}
