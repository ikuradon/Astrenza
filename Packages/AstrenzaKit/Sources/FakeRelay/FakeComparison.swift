import NostrCrypto
import NostrKit

#if DEBUG
  /// How a fake relay compares what it has with what a client has (NIP-77).
  public enum FakeComparison: Hashable, Sendable {
    case honest
    /// Compares so many of its newest events alone, and says nothing of the others.
    case newest(Int)
    /// Drops the connection at every message of a comparison.
    case breaksOff
    /// Never answers one.
    case silent
    /// Answers what no comparison holds.
    case nonsense
    /// Answers every message with other fingerprints, without an end.
    case endless
    /// Names these as its own, too, whatever the filter is.
    case claims([Negentropy.Item])
  }

  extension FakeRelay {
    mutating func compare(_ message: ClientMessage) -> [RelayMessage] {
      switch message {
      case .negOpen(let id, let filter, let first):
        guard let comparison = config.comparison else {
          return [.negErr(subscriptionID: id, reason: RelayReason("blocked: NIP-77 is not supported here"))]
        }
        var held = events.filter(filter.matches).map { Negentropy.Item(createdAt: $0.createdAt, id: $0.id) }
        if case .claims(let more) = comparison { held += more }
        if case .newest(let count) = comparison { held = held.sorted().suffix(count) }
        comparisons[id] = Negentropy(held)
        return reply(id, first)
      case .negMsg(let id, let text): return reply(id, text)
      case .negClose(let id):
        comparisons[id] = nil
        return []
      default: return []
      }
    }

    private func reply(_ id: String, _ text: String) -> [RelayMessage] {
      guard let held = comparisons[id] else {
        return [.negErr(subscriptionID: id, reason: RelayReason("closed: no such comparison"))]
      }
      func says(_ bytes: [UInt8]) -> [RelayMessage] { [.negMsg(subscriptionID: id, message: Hex.encode(bytes))] }
      switch config.comparison {
      case .silent, nil: return []
      case .nonsense: return says([0x61, 0, 0, 2, 0x7F])
      case .endless: return says([0x61, 0, 0, 1] + [UInt8](repeating: 7, count: 16))
      default:
        guard let bytes = Hex.decode(text), let reply = try? held.answer(bytes, isAnswering: true).reply else {
          return [.negErr(subscriptionID: id, reason: RelayReason("invalid: what you said makes no sense"))]
        }
        return says(reply)
      }
    }
  }
#endif
