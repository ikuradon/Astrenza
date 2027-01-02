import HomeTimeline
import TimelineRows

/// The room a profile's header has for what somebody writes of themselves, apart from their name: their bio, and below it
/// their website and their lightning address. The height of the header hangs on it and not on what came last
/// (`ProfileHeaderRow.room`).
public enum ProfileRoom: Hashable, Sendable {
  /// Nothing of the person is on this device, and it may still come: as much as a long bio takes.
  case kept
  /// What this takes, nothing for what there is not. `facts`: how many of the other two there are.
  case fitting(ProfileBio, facts: Int)

  init(for header: ProfileHeader) {
    if header.profile?.isStored != true, header.isAwaited {
      self = .kept
    } else {
      self = .fitting(header.bio, facts: [header.website != nil, header.lightning != nil].count { $0 })
    }
  }
}

/// A profile that came gives its header the height it needs, but not under the eyes of who reads below it.
extension HomeTimelineSource {
  /// A pull, or the account wrote its own profile here just now: the header has the height it needs, on screen too.
  public func askForRoom() {
    if let row = profile?.row, row.room != ProfileRoom(for: row.header) { profile?.roomAsked = true }
  }

  /// This list shows in place of `other`, of the same person, with the header as it stands there.
  public func takeHeader(asIn other: HomeTimelineSource) {
    guard let shown = other.profile, let room = shown.row?.room, let row = profile?.row else { return }
    if row.room != room { profile?.headerChanged = true }
    profile?.row?.room = room
    if shown.moved { profile?.moved = true }
  }

  /// The header's room follows what is known as soon as it may, but never while the list decelerates. Whether it did.
  func fitRoom(_ state: inout ProfileListState) -> Bool {
    guard var row = state.row, row.openedBio == nil else { return false }
    let room = ProfileRoom(for: row.header)
    guard room != row.room, mayFit(state) else { return false }
    row.room = room
    (state.row, state.headerChanged, state.roomAsked) = (row, true, false)
    return true
  }

  /// As a pin that comes late (`takePins()`): at once until the reader has touched the list, at a pull, and while the header
  /// is off the screen. One's own profile is no exception: what the relays bring for it comes unasked too.
  private func mayFit(_ state: ProfileListState) -> Bool {
    guard let growthHold, state.moved, !state.roomAsked else { return true }
    return state.shown && !growthHold.isOnScreen(.row(ProfileListState.headerRowID))
  }
}
