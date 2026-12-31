import NostrKit
import RelayCore

// What goes over the pool's sockets, for the page "Data use": counted in memory, and written by whoever keeps the meter.
extension RelayPool {
  func countSent(_ message: [UInt8], on key: SessionKey) {
    guard let meter = environment.meter else { return }
    let size = slots[key]?.sizes?.up.size(of: message) ?? Int64(message.count)
    meter.count(.relay(key.relay)) { $0.up += size }
  }

  /// `isCurrent`: of the session's socket now. One that was closed or replaced meanwhile counts as well, its messages came
  /// all the same, but by their text: how it was compressed is not known any more.
  func count(_ event: TransportEvent, on key: SessionKey, isCurrent: Bool) {
    guard let meter = environment.meter else { return }
    switch event {
    case .opened:
      let compression = isCurrent ? slots[key]?.connection?.compression : nil
      if let compression { slots[key]?.sizes = WireSizes(compression) }
      meter.count(.relay(key.relay)) { $0.connections += 1 }
    case .message(let bytes):
      let size = isCurrent ? slots[key]?.sizes?.down.size(of: bytes) : nil
      meter.count(.relay(key.relay)) { $0.down += size ?? Int64(bytes.count) }
    case .pong, .closed: break
    }
  }

  /// `failures`: attempts that failed and connections that were lost since the last healthy one, before and now.
  func countFailures(from before: Int, to now: Int, on relay: RelayURL) {
    guard now > before else { return }
    environment.meter?.count(.relay(relay)) { $0.failures += Int64(now - before) }
  }

  func countUse(of key: SessionKey, asking filters: [Filter]) {
    guard let meter = environment.meter else { return }
    let purposes = environment.purpose ?? RelayPurposes(asked: filters, ofOwn: isOwn(key))
    meter.count(.relay(key.relay)) { $0.purposes.formUnion(purposes) }
  }

  func countUse(of key: SessionKey, sending event: Event) {
    guard let meter = environment.meter else { return }
    let purposes = environment.purpose ?? RelayPurposes(sent: event, toOwn: isOwn(key))
    meter.count(.relay(key.relay)) { $0.purposes.formUnion(purposes) }
  }

  /// Not by the role alone: discovery and queries open one of the account's own relays as any other.
  private func isOwn(_ key: SessionKey) -> Bool {
    slots[key]?.role == .own || ownRelays[key.account]?.contains(key.relay) == true
  }
}

extension RelayPurposes {
  /// What a request with these filters is for. A search and messages are told by what is asked, whatever else the relay
  /// is for.
  init(asked filters: [Filter], ofOwn isOwn: Bool) {
    if filters.contains(where: { $0.search != nil }) {
      self = .search
    } else if filters.contains(where: { $0.kinds?.contains(Self.wrappedMessage) == true }) {
      self = .messages
    } else if isOwn {
      self = .own
    } else {
      self = filters.allSatisfy(Self.isLookup) ? .lookups : .people
    }
  }

  init(sent event: Event, toOwn isOwn: Bool) {
    self = event.kind == Self.wrappedMessage ? .messages : isOwn ? .own : .people
  }

  /// NIP-59.
  private static let wrappedMessage = 1059

  /// Asks for replaceable events alone: profiles and lists of every sort.
  private static func isLookup(_ filter: Filter) -> Bool {
    guard let kinds = filter.kinds, !kinds.isEmpty else { return false }
    return kinds.allSatisfy { $0 == 0 || $0 == 3 || (10_000..<20_000).contains($0) || (30_000..<40_000).contains($0) }
  }
}
