import AstrenzaCore
import RelayPool
import SyncCore

/// How many relays the sync reads, which follows the network more slowly than everything else: where fewer are read on
/// mobile data, a train that stops for thirty seconds in a station with Wi-Fi would have the app connect to a dozen
/// relays more and leave them again.
struct NetworkBudget {
  static let settling: Interval = .seconds(60)

  /// Mobile data mode counts, and Low Data Mode (`OutboxBudget.relays(mobileData:savesData:mode:)`).
  var isMobile = false
  var savesData = false
  /// An available path was told of: from then on another one is a change, and not the start.
  var knowsPath = false
}

// Mobile data mode (R7).
extension Sync {
  public func setMobileData(_ on: Bool) async { await setMobileData(on, picturesWait: on) }

  /// Mobile data mode on or off: the app decides from the setting and the network path. What it means for pictures
  /// (`picturesWait`, `PictureLoading.waitsForTap`) holds at once: through the user's preview server they load there
  /// too, and the relays' budget stays the small one. Low Data Mode coming on during mobile data changes only this, and
  /// every list hears of it from the state.
  ///
  /// `settles`: the network changed, and the relays follow once the phone stayed on the new one for a while. At a start
  /// and in the background they follow at once: every connection is made anew then anyway.
  public func setMobileData(_ on: Bool, picturesWait: Bool, settles: Bool = false) async {
    guard !stopped else { return }
    let isNew = on != state.mobileData
    if isNew || picturesWait != state.picturesWait {
      (state.mobileData, state.picturesWait) = (on, picturesWait)
      publish()
    }
    guard !budgetIsSettled else { return timers.cancel(.budget) }
    guard settles, budget.knowsPath, foreground else { return await settleBudget() }
    if isNew { timers.schedule(.budget, at: now + NetworkBudget.settling) }
  }

  /// The path says whether Low Data Mode is on, after the app decided on mobile data mode: at the start the relays follow
  /// at once here too.
  func noteLowData(_ isOn: Bool) async {
    let isFirst = !budget.knowsPath
    (budget.knowsPath, indexes.pathIsConstrained) = (true, isOn)
    guard !budgetIsSettled else { return timers.cancel(.budget) }
    guard !isFirst else { return await settleBudget() }
    if budget.savesData != isOn { timers.schedule(.budget, at: now + NetworkBudget.settling) }
  }

  private var budgetIsSettled: Bool {
    budget.isMobile == state.mobileData && budget.savesData == indexes.pathIsConstrained
  }

  /// The pool's relay budget and the plan follow the network. The pool's limit changes first: a lower one refuses no
  /// session the new plan keeps, since a new plan closes the relays it drops before it opens others.
  func settleBudget() async {
    timers.cancel(.budget)
    guard !stopped, !budgetIsSettled else { return }
    (budget.isMobile, budget.savesData) = (state.mobileData, indexes.pathIsConstrained)
    await pool.setSessionLimits(sessionLimits)
    await enqueue(.sync(.mobileData(budget.isMobile, savesData: budget.savesData)))
  }
}
