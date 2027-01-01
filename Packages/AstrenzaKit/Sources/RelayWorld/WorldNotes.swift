import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Debug builds only, like the rest of the world (decision 0002, M2b-6b).
#if DEBUG
  /// The by-id lookups a world hosts, and how they ended.
  public struct WorldNotes: Sendable {
    var lookups = NoteLookups()
    var contexts: [Int: IdPlanner.Context] = [:]
    /// The end of each lookup, by its number.
    public internal(set) var results: [Int: NoteLookupResult] = [:]
    /// Every lookup request sent, with its relay.
    public internal(set) var requests: [RequestID: RelayURL] = [:]
  }

  // The world as the sync shell of by-id lookups (`Sync+Notes`): it plans each wave with `NoteLookups` over a fixed
  // context, submits the requests on the relays' sessions without recording a filter shape, ends each wave at its
  // deadline, and reads back which notes the store holds. Nothing reaches the sync machine.
  extension World {
    /// Starts a by-id lookup; its end goes to `notes.results` under the returned number.
    @discardableResult
    public mutating func lookUpNotes(_ ids: [PostName], hints: [PostName: NoteHints], context: IdPlanner.Context) -> Int
    {
      let lookup = notes.lookups.start(ids, hints: hints, mobileData: context.mobileData)
      notes.contexts[lookup] = context
      deferred.append(.noteWave(lookup))
      runDeferred()
      return lookup
    }

    mutating func advanceNotes(_ lookup: Int) {
      while notes.lookups.isRunning(lookup), !notes.lookups.waveRunning(lookup) {
        clock.cancel(.noteLookup(lookup))
        let stored = (try? store.posts(named: notes.lookups.ids(of: lookup))) ?? []
        let found = Set(stored.map { .id($0.id) } + stored.compactMap(\.articleAddress).map(PostName.address))
        let context = notes.contexts[lookup] ?? IdPlanner.Context()
        switch notes.lookups.nextWave(lookup, found: found, context: context) {
        case .ended(let result):
          notes.results[lookup] = result
          notes.contexts[lookup] = nil
          records.log.append("t=\(clock.now.milliseconds) note lookup \(lookup) ended")
        case .requests(let requests):
          clock.schedule(.noteLookup(lookup), at: clock.now + NoteLookups.deadline)
          for request in requests {
            notes.requests[request.spec.id] = request.relay
            records.submitted[request.spec.id] = request.spec.mode
            guard sessions[request.relay] != nil else {
              _ = notes.lookups.finished(request.spec.id, answered: false)
              continue
            }
            input(.submit(request.spec), to: request.relay)
          }
        }
      }
    }

    mutating func noteRequestFinished(_ id: RequestID, answered: Bool) {
      guard let lookup = notes.lookups.finished(id, answered: answered) else { return }
      advanceNotes(lookup)
    }

    mutating func noteLookupExpired(_ lookup: Int) {
      for (relay, id) in notes.lookups.expire(lookup) { input(.cancel(id), to: relay) }
      advanceNotes(lookup)
    }
  }
#endif
