import HomeTimeline
import NostrKit
import RelayCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b), like the modules it uses.
#if DEBUG
  extension HomeReplayTrace {
    /// Virtual milliseconds recorded after the plan's end, so the last relay pages and lookups are in the trace.
    public static let settle: Int64 = 3_000
    /// Frames a gap load may run at most before the recorder stops waiting for it.
    static let maximumFillFrames = 3_000
    /// Frames relay A stays away in the gap load its drop stalls (as in the unit test workload).
    static let dropFrames = 10

    /// Runs the seed's `HomeWorldPlan` in virtual time, one frame step at a time, the way the unit test workload feeds
    /// it, and records what the store held before the sync started, every batch it inserted, the sync's gaps when they
    /// changed, the notes only a lookup stores (`HomeWorldPlan.lookedUp`), and the spare top inserts of a repeated
    /// fling attempt (`coastInserts(after:)`) and the notes the relaunch stores (`relaunchInserts(after:)`). Then it records the gap loads the workload's exercises run (UX-3): relay
    /// B's gap in the middle, and the gap at the bottom twice, first with relay A dropping its connection under the
    /// load, then once relay A is back. The reader's other exercises are left out, because they depend on what the
    /// screen shows.
    public static func record(seed: UInt64) -> HomeReplayTrace {
      var world = HomeWorld(plan: HomeWorldPlan(seed: seed))
      world.start()
      var frames: [(at: Int64, events: [Event])] = []
      var gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])] = []
      let duration = HomeWorldPlan.duration + settle
      var time: Int64 = 0
      while time < duration {
        time += frameStep
        let events = world.advance(to: time)
        if !events.isEmpty { frames.append((time, events)) }
        let gaps = world.gaps
        if gaps != (gapFrames.last?.gaps ?? []) { gapFrames.append((time, gaps)) }
      }
      let fills = recordFills(&world, after: time)
      let held =
        world.plan.preloaded + frames.flatMap(\.events) + fills.flatMap { $0.batches.flatMap(\.self) }
        + world.plan.lookedUp
      let spares = coastInserts(after: held.map(\.createdAt).max() ?? World.epoch)
      return HomeReplayTrace(
        seed: seed, authors: HomeWorld.follows, initial: world.plan.preloaded, frames: frames, duration: duration,
        gapFrames: gapFrames, fills: fills, lookedUp: world.plan.lookedUp, coastInserts: spares,
        relaunchInserts: relaunchInserts(after: spares.map(\.createdAt).max() ?? World.epoch))
    }

    /// The relaunch's notes (`relaunchInserts`): `relaunchInsertCount` short notes of the home authors in turn, a
    /// second apart from `newest` on, so each is newer than every other event of the trace and than the note before it.
    public static func relaunchInserts(after newest: Int64) -> [Event] {
      (0..<relaunchInsertCount).map { index in
        HomeWorldPlan.authors[index % HomeWorldPlan.authors.count].sign(
          createdAt: newest + 1 + Int64(index), kind: 1, content: "relaunch note \(index)")
      }
    }

    /// The spare top inserts (`coastInserts`): `coastInsertCount` short notes of the home authors in turn, a second
    /// apart from `newest` on, so each is newer than every other event of the trace and than the spare before it.
    static func coastInserts(after newest: Int64) -> [Event] {
      (0..<coastInsertCount).map { index in
        HomeWorldPlan.authors[index % HomeWorldPlan.authors.count].sign(
          createdAt: newest + 1 + Int64(index), kind: 1, content: "coast insert \(index)")
      }
    }

    /// The gap loads after the plan, from virtual time `start` on.
    static func recordFills(_ world: inout HomeWorld, after start: Int64) -> [Fill] {
      var time = start
      var fills: [Fill] = []
      if let middle = world.gaps.last(where: { $0.lowerBound > World.epoch }) {
        fills.append(world.recordFill(middle, at: &time))
      }
      let relayA = HomeWorldPlan.relays[0]
      guard let bottom = world.gaps.first(where: { $0.lowerBound < World.epoch }) else { return fills }
      fills.append(world.recordFill(bottom, at: &time, dropping: relayA))
      // Relay A resumes once its connection is open again; what it brings settles first. What the store inserts
      // meanwhile (nothing, with these plans) goes with the next load, which `decoded()` refuses unless it lies
      // in that gap.
      var waited = 0
      var meanwhile: [Event] = []
      while world.link(relayA) != .open || waited < 120, waited < maximumFillFrames {
        time += frameStep
        waited += 1
        meanwhile += world.advance(to: time)
      }
      if let again = world.gaps.first(where: { $0.lowerBound == bottom.lowerBound }) {
        fills.append(world.recordFill(again, at: &time, before: meanwhile))
      }
      return fills
    }

    /// The failure a gap load's stop shows (as the app's `HomeGapReason.failure`).
    public static func failure(_ stop: RangeStop) -> HomeGapFailure {
      switch stop {
      case .paused(.networkPathDown): .noConnection
      case .paused(.background): .background
      case .stalled(.unreachable): .unreachable
      case .stalled(.silent), .timeLimit: .silent
      case .stalled(.auth): .auth
      case .stalled(.refused), .cannotServe: .refused
      case .stalled(.saturatedSecond): .saturated
      case .stalled(.relayHasMore), .stalled(.pageBudget), .stalled(.limitsChanged), .replanned,
        .backfillStopped:
        .incomplete
      }
    }
  }

  extension HomeWorld {
    /// The user tapped the gap row of `range` (one of the sync's gaps): the sync's fill runs frame by frame until it
    /// ended, and returns what it stored (after `before`). `dropping`: that relay drops its connection in the frame of
    /// the tap and is reachable again `HomeReplayTrace.dropFrames` frames later.
    mutating func recordFill(
      _ range: ClosedRange<Int64>, at time: inout Int64, dropping relay: RelayURL? = nil, before: [Event] = []
    ) -> HomeReplayTrace.Fill {
      let gaps = self.gaps
      let stops = gapStops.count
      fillGap(range)
      if let relay { outage(relay) }
      var batches: [[Event]] = before.isEmpty ? [] : [before]
      var frames = 0
      repeat {
        time += HomeReplayTrace.frameStep
        frames += 1
        let events = advance(to: time)
        if !events.isEmpty { batches.append(events) }
        if let relay, frames == HomeReplayTrace.dropFrames { reachable(relay) }
      } while (isFillingGap || (relay != nil && frames <= HomeReplayTrace.dropFrames))
        && frames < HomeReplayTrace.maximumFillFrames
      let failure = gapStops.stops(since: stops).first { $0 != .stalled(.pageBudget) }
      return HomeReplayTrace.Fill(
        gaps: gaps, range: range, batches: batches, failure: failure.map(HomeReplayTrace.failure), gapsAfter: self.gaps)
    }
  }
#endif
