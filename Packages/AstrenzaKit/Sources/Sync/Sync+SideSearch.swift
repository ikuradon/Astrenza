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
  /// not known yet. An earlier try to read what one says of itself may have failed for want of a network, so it counts
  /// for nothing here.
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
    let silent = relays.filter { state.relays[$0]?.searches != true }
    self.side?.asksInformation = Set(silent.filter { state.relays[$0]?.information != .read })
    return Dictionary(uniqueKeysWithValues: silent.map { ($0, LeftOutReason.doesNotSearchWords) })
  }

  /// Opens a session where it is not known whether the relay searches: the pool reads what the relay says of itself with
  /// it, or tries again, and no request goes out. Also when a network path came back.
  func askWhoSearches() async {
    guard let side, let filter = side.subject.asked else { return }
    for relay in side.asksInformation.sorted() where !stopped {
      if await ensureQuerySession(relay, for: .request([filter])) {
        await pool.fetchInformation(relay)
      } else {
        await informationCame(from: relay)
      }
    }
  }

  /// What the relay says of itself came, or did not: one that says it searches is asked now, and so is one that says
  /// nothing. Without a network none can say anything, so it waits for that. One that was asked and turns out not to
  /// search is asked no more, and what it sent for the words is forgotten.
  func informationCame(from relay: RelayURL) async {
    guard let side, let machine = side.machine, let filter = side.subject.asked,
      let search = TimelineSearch(filter, of: account), relays(of: side.subject).read.contains(relay)
    else { return }
    let (information, searches) = (state.relays[relay]?.information, state.relays[relay]?.searches == true)
    if information != .read, !pathAvailable { return }
    let waited = self.side?.asksInformation.remove(relay) != nil
    guard information == .read, !searches else {
      if waited { await feedSide(.routeUsable(relay)) }
      return
    }
    guard machine.cannotServe[relay] != LeftOutReason.doesNotSearchWords else { return }
    do {
      try store.dropSearch(search, on: relay)
    } catch {
      note(.coverageStoreFailed("\(error)"))
    }
    await feedSide(.routeCannotServe(relay, reason: LeftOutReason.doesNotSearchWords))
  }

  /// A relay that knows now who reads can serve the account again. That says nothing of whether it searches.
  func asksInVain(_ input: SyncInput) -> Bool {
    guard case .routeUsable(let relay) = input else { return false }
    return side?.machine?.cannotServe[relay] == LeftOutReason.doesNotSearchWords
  }

  /// How long a slice of time at the end of the timeline may be.
  func sideLongestSlice(_ number: Int) -> Int64 {
    side?.number == number && side?.subject.asked?.search != nil
      ? EndSliceRequest.longestOfSearch : EndSliceRequest.longest
  }
}
