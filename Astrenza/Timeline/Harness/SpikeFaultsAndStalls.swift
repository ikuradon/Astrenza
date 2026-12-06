import Foundation
import TimelineSpikeKit

/// Fault injection for the probe's live sensitivity proof.
struct SpikeFault: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable {
    /// Shift the list container for exactly one Core Animation commit.
    case transient
    /// Shift the list container for the rest of the seed.
    case permanent
    /// Shift the list container in a commit outside the UI update cycle (`CATransaction.flush()` after
    /// the frame's sample), undone in the next UI update: only the probe's backstop can see it.
    case coverage
  }

  /// Where the fault is injected.
  enum Phase: Codable, Sendable, Equatable {
    /// Halfway through the first idle phase of each seed.
    case idle
    /// Mid-deceleration of the first real fling of each seed, 0.3 s after the lift (needs XCUITest).
    case fling
    /// In the UI update `frames` display frames after a fling's lift (0 = the first update after it).
    case lift(frames: Int)
    /// In the first anchor handoff frame of a drag or fling.
    case handoff
    /// In the first touched sample of a drag or fling (the UI update of the touch-down).
    case first
    /// In the first anchor handoff frame of a drag or fling, on the incoming row's marker only.
    case incoming
  }

  let kind: Kind
  let points: Double
  let phase: Phase
  /// The fault's commit is also tagged as a layout change (as if a batch had been applied): the probe
  /// must then never pass it either (it fails or is inconclusive).
  var tagged = false

  /// Parses `transient:2`, `permanent:1.5`, `coverage:2`, optionally prefixed `tagged-`, with an optional
  /// phase: `@idle` (default), `@fling`, `@lift`, `@lift+2`, `@handoff`, `@first`, `@incoming`.
  init?(argument: String) {
    let target = argument.split(separator: "@")
    let parts = target[0].split(separator: ":")
    var kindName = parts.first.map(String.init) ?? ""
    if kindName.hasPrefix("tagged-") {
      tagged = true
      kindName.removeFirst("tagged-".count)
    }
    guard parts.count == 2, target.count <= 2, let kind = Kind(rawValue: kindName), let points = Double(parts[1])
    else { return nil }
    let name = target.count == 2 ? String(target[1]) : "idle"
    switch name {
    case "idle": phase = .idle
    case "fling": phase = .fling
    case "handoff": phase = .handoff
    case "first": phase = .first
    case "incoming": phase = .incoming
    case "lift": phase = .lift(frames: 0)
    default:
      guard name.hasPrefix("lift+"), let frames = Int(name.dropFirst(5)), frames >= 0 else { return nil }
      phase = .lift(frames: frames)
    }
    self.kind = kind
    self.points = points
  }
}

/// A fault injected in a phase, and whether the judge flagged it.
struct SpikePhaseFault: Codable, Sendable {
  /// First sample that saw the shift.
  let sampleIndex: Int
  /// Fling: the sample fell in a hitch window (judged against the envelope).
  let inHitchWindow: Bool
  /// First failing (or inconclusive) sample at or after `sampleIndex`; `nil` when none.
  let detectedAtSample: Int?
  /// Phase status: the fault is flagged when the phase did not pass.
  let verdict: String
}

/// How often a fling stalls (no motion, then a catch-up; `ProbePhaseResult.stalledSamples`) in the
/// sample right after a sample that presented a height change, against the same after the other
/// samples of the deceleration. Counted by the batch timing (a batch tagged on the sample) and by the
/// observed presentation (`ProbePhaseResult.observedChanges`: the rows' presented geometry changed). A
/// stall right after an observed change is judged (never excused); one after a tagged change inside its
/// mutation window makes the interaction inconclusive. This measures how often an implementation
/// stutters after a change.
struct PostChangeStalls: Codable, Sendable {
  var changeSamples = 0
  var changeFollowedByStall = 0
  var otherSamples = 0
  var otherFollowedByStall = 0
  /// By observed presentation: samples whose presented geometry changed, those followed by a stall, and
  /// the stalls judged because of it (`ProbePhaseResult.unexcusedStalls`).
  var observedChangeSamples = 0
  var observedChangeFollowedByStall = 0
  var unexcusedStalls = 0
  /// Stall rates after change samples and after the others, and their ratio.
  private(set) var changeStallRate: Double?
  private(set) var otherStallRate: Double?
  private(set) var ratio: Double?

  init() {}

  /// Samples from the lift to the second-to-last of a fling record.
  init(record: ProbePhaseRecord, stalled: [Int], observedChanges: [Int] = [], unexcused: [Int] = []) {
    guard let lift = record.liftIndex, lift < record.samples.count - 1 else { return }
    let stalls = Set(stalled)
    let observed = Set(observedChanges)
    unexcusedStalls = unexcused.count
    for index in lift..<(record.samples.count - 1) {
      let followed = stalls.contains(index + 1)
      if observed.contains(index) {
        observedChangeSamples += 1
        if followed { observedChangeFollowedByStall += 1 }
      }
      if record.samples[index].heightChangeApplied {
        changeSamples += 1
        if followed { changeFollowedByStall += 1 }
      } else {
        otherSamples += 1
        if followed { otherFollowedByStall += 1 }
      }
    }
    updateRates()
  }

  mutating func add(_ other: PostChangeStalls) {
    changeSamples += other.changeSamples
    changeFollowedByStall += other.changeFollowedByStall
    otherSamples += other.otherSamples
    otherFollowedByStall += other.otherFollowedByStall
    observedChangeSamples += other.observedChangeSamples
    observedChangeFollowedByStall += other.observedChangeFollowedByStall
    unexcusedStalls += other.unexcusedStalls
    updateRates()
  }

  private mutating func updateRates() {
    changeStallRate = changeSamples > 0 ? Double(changeFollowedByStall) / Double(changeSamples) : nil
    otherStallRate = otherSamples > 0 ? Double(otherFollowedByStall) / Double(otherSamples) : nil
    if let changeStallRate, let otherStallRate, otherStallRate > 0 {
      ratio = changeStallRate / otherStallRate
    } else {
      ratio = nil
    }
  }
}
