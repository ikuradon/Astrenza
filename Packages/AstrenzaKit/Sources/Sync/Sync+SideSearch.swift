import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

// A search in Home's place (`SideSync`; decision 0005, section 4): where its words may go, and what the store keeps of it.
extension Sync {
  /// The store and its writer hear of the search the timeline is about to start with (none: a timeline of another
  /// kind). The relays the machine must not ask, with the reason: those that do not search, and those of which that is
  /// not known yet.
  func startSearch(as prefix: String) async -> [RelayURL: String] {
    guard let side, let filter = side.subject.asked, let search = TimelineSearch(filter, of: account) else {
      await writer.note(nil, for: "")
      return [:]
    }
    let relays = relays(of: side.subject).read
    do {
      try store.noteSearch(search, on: relays)
    } catch {
      // Nothing it finds can be told from other posts then: the timeline stays empty, and claims nothing.
      note(.coverageStoreFailed("\(error)"))
    }
    await writer.note(search, for: prefix + "-")
    let silent = relays.filter { state.relays[$0]?.searches != true && state.relays[$0]?.information != .unreadable }
    self.side?.asksInformation = Set(silent.filter { (state.relays[$0]?.information ?? .notAsked) == .notAsked })
    return Dictionary(uniqueKeysWithValues: silent.map { ($0, LeftOutReason.doesNotSearchWords) })
  }

  /// Opens a session where it is not known whether the relay searches: the pool reads what the relay says of itself with
  /// it, and no request goes out.
  func askWhoSearches() async {
    guard let side, let filter = side.subject.asked else { return }
    for relay in side.asksInformation.sorted() where !stopped {
      if await !ensureQuerySession(relay, for: .request([filter])) { await informationCame(from: relay) }
    }
  }

  /// What the relay says of itself came, or did not: one that says it searches is asked now, and so is one that says
  /// nothing.
  func informationCame(from relay: RelayURL) async {
    guard side?.asksInformation.remove(relay) != nil else { return }
    if state.relays[relay]?.information == .read, state.relays[relay]?.searches != true { return }
    await feedSide(.routeUsable(relay))
  }

  /// How long a slice of time at the end of the timeline may be.
  func sideLongestSlice(_ number: Int) -> Int64 {
    side?.number == number && side?.subject.asked?.search != nil
      ? EndSliceRequest.longestOfSearch : EndSliceRequest.longest
  }
}
