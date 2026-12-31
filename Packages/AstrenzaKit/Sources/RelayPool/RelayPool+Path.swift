import AstrenzaCore

/// What the system said of the path and the sessions do not know yet.
struct PathNews {
  /// Changes of a path that changed so lately are taken as one: a phone between two networks says up to ten things in a
  /// second, and each would end every attempt to connect.
  static let settling: Interval = .seconds(3)

  /// The last thing said; nil before the first.
  var latest: NetworkPathStatus?
  var isSettling = false
  /// Something changed since the sessions were told.
  var isPending = false
}

// The network path (decision 0002, "Transport").
extension RelayPool {
  /// A network path update. A path that goes away, comes back or changes its interfaces closes and opens connections at
  /// once; what changes within the next seconds waits until they are over. One that shows no change may still have
  /// killed the sockets (another Wi-Fi), so each open one is asked for a sign of life.
  public func setNetworkPath(_ status: NetworkPathStatus) {
    let before = pathNews.latest
    pathNews.latest = status
    guard let before else {
      // The first word on the path is no change, unless there is none: the sessions took one for granted.
      if status.available { path = status } else { tell(status) }
      return
    }
    guard status.available != before.available || status.interfaces != before.interfaces else {
      if !pathNews.isPending { path = status }
      for key in slots.keys.sorted() { feed(.pathUpdated, to: key) }
      return
    }
    if pathNews.isSettling { pathNews.isPending = true } else { tell(status) }
  }

  func pathSettled() {
    pathNews.isSettling = false
    guard pathNews.isPending, let latest = pathNews.latest else { return }
    pathNews.isPending = false
    tell(latest)
  }

  /// The outage rule comes last: it lets the relays that failed start over, and the attempts it begins would be ended by
  /// the news of the path.
  private func tell(_ status: NetworkPathStatus) {
    path = status
    if status.available {
      // One that goes away is no such news: the next one that comes connects at once.
      pathNews.isSettling = true
      timers.schedule(.path, at: now + PathNews.settling)
    }
    for key in slots.keys.sorted() { feed(.networkPath(available: status.available), to: key) }
    runOutage(outage.handle(.networkPath(available: status.available), now: now))
  }
}
