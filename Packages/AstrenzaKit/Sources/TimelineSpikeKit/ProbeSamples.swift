import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Where the probe saw an anchor's marker on one sample, in window coordinates taken from presentation
  /// layers. `minY == nil` means the marker was not found in the window (or only outside every clipping
  /// ancestor, which is not on screen).
  public struct AnchorObservation: Hashable, Sendable, Codable {
    public let rowID: TimelineRowID
    /// Raw (unclipped) position and height of the row's marker: the row's geometry.
    public let minY: Double?
    public let height: Double
    /// The raw rect overlaps the viewport but no part of it survives clipping by its clipping ancestors
    /// (kept separately from the raw position, which stays the row's geometry).
    public let hiddenByClipping: Bool

    public init(rowID: TimelineRowID, minY: Double?, height: Double, hiddenByClipping: Bool = false) {
      self.rowID = rowID
      self.minY = minY
      self.height = height
      self.hiddenByClipping = hiddenByClipping
    }

    /// Whether the observed marker is visible in `viewport` after clipping.
    public func isVisible(in viewport: ProbeViewport) -> Bool {
      guard let minY, !hiddenByClipping else { return false }
      return viewport.isVisible(minY: minY, height: height)
    }

    public static func missing(_ rowID: TimelineRowID) -> AnchorObservation {
      AnchorObservation(rowID: rowID, minY: nil, height: 0)
    }
  }

  /// A row seen in one sample, besides the anchors: the bridge rows of anchor handoffs and the content of a
  /// relaunch restore.
  public struct RowObservation: Hashable, Sendable, Codable {
    public let rowID: TimelineRowID
    public let minY: Double
    public let height: Double
    /// The row's index in the store when the sample was taken (relative order only).
    public let order: Int?
    /// Some part of the row is inside the viewport after clipping by every clipping ancestor.
    public let visible: Bool

    public init(rowID: TimelineRowID, minY: Double, height: Double, order: Int?, visible: Bool) {
      self.rowID = rowID
      self.minY = minY
      self.height = height
      self.order = order
      self.visible = visible
    }
  }

  /// A row's index in the store at one sample (relative order only).
  public struct RowOrder: Hashable, Sendable, Codable {
    public let rowID: TimelineRowID
    public let order: Int

    public init(rowID: TimelineRowID, order: Int) {
      self.rowID = rowID
      self.order = order
    }
  }

  /// One probe sample: what one Core Animation commit put on screen.
  public struct ProbeSample: Hashable, Sendable, Codable {
    /// Model time of the UI update that committed (seconds, `CACurrentMediaTime` base).
    public var timestamp: Double
    /// The pinned top anchor. `nil` means the probe had no anchor at all (always a failure).
    public var topAnchor: AnchorObservation?
    /// The pinned secondary mid-viewport anchor, in phases that check it.
    public var secondaryAnchor: AnchorObservation?
    /// Scroll requested through the scripted-scroll contract since the previous sample, points
    /// (positive = content moves up).
    public var intendedScrollDelta: Double
    /// Finger y in window coordinates from the passive gesture observer (last known position).
    public var fingerY: Double?
    /// A height change or insert was applied in this frame (excluded from decay calibration).
    public var heightChangeApplied: Bool
    /// Index of the UI update (frame) the sample belongs to.
    public var frame: Int
    /// Taken by the backstop observer after a commit outside the UI update cycle (a second commit in the
    /// same frame). Judged like any other sample.
    public var outOfCycle: Bool
    /// The finger was down when the sample was taken.
    public var touching: Bool
    /// Every row the probe saw near the viewport, for anchor handoffs (bridges) and restore.
    public var rows: [RowObservation]
    /// Rows whose layout changed in this frame's batch (height changes, inserts, removals).
    public var changedRows: [TimelineRowID]
    /// Store order, at this sample, of the changed rows still in the store (height changes and inserts).
    public var changedOrders: [Int]
    /// Store order, at this sample, of every anchor pinned so far in the phase (on screen or not), so a
    /// bridge row can be proven rigid with an anchor that is not on screen.
    public var anchorOrders: [RowOrder]
    /// Ids of the harness requests (scripted mutations) applied in the batch this sample presents.
    public var appliedRequests: [Int]
    /// Any store batch was applied in the update this sample presents, content-only ones included (resolves
    /// without a height change, which tag no layout change and no request). Reports from before it was logged
    /// decode it as `true`: unknown is never "no batch".
    public var batchApplied: Bool
    /// The report logged `batchApplied` (true or false); `false` when the key is missing or null, where
    /// `batchApplied` reads `true`. Only a logged batch is evidence that one was presented
    /// (`AnchorHandoff.batchSuccessor`). Not encoded: a sample made in memory logs its batch.
    public var batchLogged = true
    /// Relaunch restore: the list's ruler and visible region when the sample was taken (contemporaneous;
    /// `nil` while the list had not reported them).
    public var rulerY: Double?
    public var listViewport: ProbeViewport?

    public init(
      timestamp: Double, topAnchor: AnchorObservation?, secondaryAnchor: AnchorObservation? = nil,
      intendedScrollDelta: Double = 0, fingerY: Double? = nil, heightChangeApplied: Bool = false, frame: Int? = nil,
      outOfCycle: Bool = false, touching: Bool = false, rows: [RowObservation] = [], changedRows: [TimelineRowID] = [],
      changedOrders: [Int] = [], anchorOrders: [RowOrder] = [], appliedRequests: [Int] = [], rulerY: Double? = nil,
      listViewport: ProbeViewport? = nil, batchApplied: Bool = false
    ) {
      self.timestamp = timestamp
      self.topAnchor = topAnchor
      self.secondaryAnchor = secondaryAnchor
      self.intendedScrollDelta = intendedScrollDelta
      self.fingerY = fingerY
      self.heightChangeApplied = heightChangeApplied
      self.frame = frame ?? Int((timestamp * 1_000_000).rounded())
      self.outOfCycle = outOfCycle
      self.touching = touching
      self.rows = rows
      self.changedRows = changedRows
      self.changedOrders = changedOrders
      self.anchorOrders = anchorOrders
      self.appliedRequests = appliedRequests
      self.rulerY = rulerY
      self.listViewport = listViewport
      self.batchApplied = batchApplied
    }

    private enum CodingKeys: String, CodingKey {
      case timestamp, topAnchor, secondaryAnchor, intendedScrollDelta, fingerY, heightChangeApplied, frame, outOfCycle
      case touching, rows, changedRows, changedOrders, anchorOrders, appliedRequests, rulerY, listViewport, batchApplied
    }

    /// Fields added after the first reports decode with their defaults, so older reports replay.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      timestamp = try container.decode(Double.self, forKey: .timestamp)
      topAnchor = try container.decodeIfPresent(AnchorObservation.self, forKey: .topAnchor)
      secondaryAnchor = try container.decodeIfPresent(AnchorObservation.self, forKey: .secondaryAnchor)
      intendedScrollDelta = try container.decodeIfPresent(Double.self, forKey: .intendedScrollDelta) ?? 0
      fingerY = try container.decodeIfPresent(Double.self, forKey: .fingerY)
      heightChangeApplied = try container.decodeIfPresent(Bool.self, forKey: .heightChangeApplied) ?? false
      frame = try container.decodeIfPresent(Int.self, forKey: .frame) ?? Int((timestamp * 1_000_000).rounded())
      outOfCycle = try container.decodeIfPresent(Bool.self, forKey: .outOfCycle) ?? false
      touching = try container.decodeIfPresent(Bool.self, forKey: .touching) ?? false
      rows = try container.decodeIfPresent([RowObservation].self, forKey: .rows) ?? []
      changedRows = try container.decodeIfPresent([TimelineRowID].self, forKey: .changedRows) ?? []
      changedOrders = try container.decodeIfPresent([Int].self, forKey: .changedOrders) ?? []
      anchorOrders = try container.decodeIfPresent([RowOrder].self, forKey: .anchorOrders) ?? []
      appliedRequests = try container.decodeIfPresent([Int].self, forKey: .appliedRequests) ?? []
      rulerY = try container.decodeIfPresent(Double.self, forKey: .rulerY)
      listViewport = try container.decodeIfPresent(ProbeViewport.self, forKey: .listViewport)
      let logged = try container.decodeIfPresent(Bool.self, forKey: .batchApplied)
      batchApplied = logged ?? true
      batchLogged = logged != nil
    }

    /// A batch that changes layout (height change, insert, removal) was tagged on this sample.
    public var isTaggedChange: Bool { heightChangeApplied || !changedRows.isEmpty }

    /// Store order of `rowID` at this sample: from the anchor orders or the observed rows.
    public func order(of rowID: TimelineRowID) -> Int? {
      anchorOrders.first { $0.rowID == rowID }?.order ?? rows.first { $0.rowID == rowID }?.order
    }

    /// The single on-screen observation of `rowID` (`nil` when not on screen or shown more than once).
    public func uniqueRow(_ rowID: TimelineRowID) -> RowObservation? {
      let matches = rows.filter { $0.rowID == rowID }
      return matches.count == 1 ? matches[0] : nil
    }

    /// The observation of `rowID` in this sample: an anchor or one of the rows.
    public func observation(of rowID: TimelineRowID) -> RowObservation? {
      if let row = rows.first(where: { $0.rowID == rowID }) { return row }
      for anchor in [topAnchor, secondaryAnchor] {
        if let anchor, anchor.rowID == rowID, let minY = anchor.minY, anchor.height > 0 {
          return RowObservation(rowID: rowID, minY: minY, height: anchor.height, order: nil, visible: true)
        }
      }
      return nil
    }
  }

  /// The independent record of a real gesture, from the list's own pan gesture recognizer and the
  /// passive finger observer (window coordinates, `CACurrentMediaTime` base).
  public struct GestureRecord: Hashable, Sendable, Codable {
    /// Finger y at touch-down.
    public var touchDownFingerY: Double?
    /// Finger y when the list's pan gesture recognizer began (the content follows from here on).
    public var panBeganFingerY: Double?
    /// The list's pan gesture recognizer began: the gesture reached the list (independent of the content).
    public var panBegan = false
    /// UI update (`ProbeSample.frame`) in which the pan gesture recognizer began, and in which the finger lifted.
    public var panBeganFrame: Int?
    public var liftFrame: Int?
    /// Time and finger y of the lift.
    public var liftTime: Double?
    public var liftFingerY: Double?
    /// Pan velocity at the lift, points per second (window y).
    public var liftVelocity: Double?
    /// When UIKit handled the end of the list's pan gesture recognizer: `CACurrentMediaTime()` as its action ran,
    /// the time base of `ProbeSample.timestamp`. Recorded only; no rule reads it.
    public var panEndedTime: Double?
    /// The list at the probe's first callback of the lift update (its display-link callback, before that update's
    /// commit). Recorded only; no rule reads it.
    public var listAtLiftUpdate: ListState?

    /// Whether the list was decelerating (`UIScrollView.isDecelerating`).
    public enum ListState: String, Hashable, Sendable, Codable {
      case decelerating
      case notYetDecelerating
    }

    public init() {}
  }

  /// The samples of one measured phase plus what the evaluator needs to judge them.
  public struct ProbePhaseRecord: Hashable, Sendable, Codable {
    public let stepIndex: Int
    public let kind: ProbePhaseKind
    public let checksSecondaryAnchor: Bool
    public let viewport: ProbeViewport
    /// UI updates (committed frames) while the phase was active.
    public let expectedFrames: Int
    /// UI updates the probe sampled after their commit. Every committed frame must be sampled.
    /// `nil` means one sample per frame (`samples.count`).
    public let coveredFrames: Int?
    public let samples: [ProbeSample]
    /// Relaunch restore only: the saved anchor's window y (ruler + saved offset).
    public let savedAnchorMinY: Double?
    /// Relaunch restore only: the saved offset from the ruler. With it, each sample is judged against its
    /// own contemporaneous ruler (`ProbeSample.rulerY`) plus this offset, and its own visible region.
    public var savedAnchorOffset: Double?
    /// Fling only: deceleration factor per millisecond. `nil` (the probe's default) calibrates it from the
    /// phase (`DecayCalibration`); tests may fix it.
    public let decayPerMillisecond: Double?
    /// Display frames in which the display link fired without a sampled commit after it (0 when the probe
    /// accounted for every frame).
    public var framesWithoutSample: Int
    /// Drag and fling: the gesture as the list's recognizer and the finger observer saw it.
    public var gesture: GestureRecord?
    /// Fling: index of the first sample taken after the lift (samples before it are finger-locked).
    public var liftIndex: Int?
    /// Presented commits from the last layout batch tagged before the phase to the phase's first sample
    /// (1 = the commit right before it); `nil` when none was recent. Leading samples within
    /// `MutationWindows.trailingSamples` of that batch are mutation-affected.
    public var commitsSinceChangeBeforeStart: Int?
    /// Drag and fling: the rows the probe saw in the commit right before the touch-down (`nil` when that
    /// commit was not observed). The first touched sample is judged against it.
    public var preTouchSample: ProbeSample?
    /// Drag and fling: the UI update (`ProbeSample.frame`) of the last store batch applied before the phase's
    /// first sample, any batch (`ProbeSample.batchApplied`); `nil` when none since the probe attached.
    public var lastBatchFrameBeforeStart: Int?

    public init(
      stepIndex: Int, kind: ProbePhaseKind, checksSecondaryAnchor: Bool, viewport: ProbeViewport, expectedFrames: Int,
      coveredFrames: Int? = nil, samples: [ProbeSample], savedAnchorMinY: Double? = nil,
      decayPerMillisecond: Double? = nil, framesWithoutSample: Int = 0, gesture: GestureRecord? = nil,
      liftIndex: Int? = nil, commitsSinceChangeBeforeStart: Int? = nil, preTouchSample: ProbeSample? = nil
    ) {
      self.stepIndex = stepIndex
      self.kind = kind
      self.checksSecondaryAnchor = checksSecondaryAnchor
      self.viewport = viewport
      self.expectedFrames = expectedFrames
      self.coveredFrames = coveredFrames
      self.samples = samples
      self.savedAnchorMinY = savedAnchorMinY
      self.decayPerMillisecond = decayPerMillisecond
      self.framesWithoutSample = framesWithoutSample
      self.gesture = gesture
      self.liftIndex = liftIndex
      self.commitsSinceChangeBeforeStart = commitsSinceChangeBeforeStart
      self.preTouchSample = preTouchSample
    }
  }
#endif
