import HomeTimeline
import NostrKit

// Debug builds only (decision 0002, M2b-6b), like the modules it uses.
#if DEBUG
  extension HomeReplayTrace {
    /// Virtual milliseconds recorded after the plan's end, so the last relay pages and lookups are in the trace.
    public static let settle: Int64 = 3_000

    /// Runs the seed's `HomeWorldPlan` in virtual time, one frame step at a time, the way the unit test workload feeds
    /// it, and records what the store held before the sync started and every batch it inserted. The reader's exercises
    /// are left out, because they depend on what the screen shows.
    public static func record(seed: UInt64) -> HomeReplayTrace {
      var world = HomeWorld(plan: HomeWorldPlan(seed: seed))
      world.start()
      var frames: [(at: Int64, events: [Event])] = []
      let duration = HomeWorldPlan.duration + settle
      var time: Int64 = 0
      while time < duration {
        time += frameStep
        let events = world.advance(to: time)
        if !events.isEmpty { frames.append((time, events)) }
      }
      return HomeReplayTrace(
        seed: seed, authors: HomeWorld.follows, initial: world.plan.preloaded, frames: frames, duration: duration)
    }
  }
#endif
