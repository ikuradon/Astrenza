import SwiftUI
import TimelineSpikeKit

/// Identifies a row inside `AnchoredStackLayout`.
struct AnchoredRowIDKey: LayoutValueKey {
  static let defaultValue: TimelineRowID? = nil
}

/// Where the layout must put one row in the next pass (restore, jump, rebase).
struct AnchoredPin: Equatable {
  var rowID: TimelineRowID
  /// Content y of the row's top.
  var y: CGFloat
  /// Increases with every new pin; a pin is applied once.
  var generation: Int
}

/// Vertical stack that places its rows relative to the held anchor row instead of from the top.
///
/// Every pass measures each row and places the anchor (the first row whose top is at or below the
/// ruler, the rule the probe uses) where the previous pass put it; rows above it stack upward and rows
/// below stack downward. A row that changes height above the anchor therefore grows upward, one below
/// grows downward, and the anchor never moves in content coordinates: no scroll offset correction is
/// needed, so drags and decelerations are never touched. Layout and placement happen in the same pass
/// as the height change, so the change and the anchoring are in one commit.
///
/// The stack reports the size `contentHeight` (a fixed virtual content space); the rows live somewhere
/// inside it around `AnchoredStackGeometry.base`.
struct AnchoredStackLayout: Layout {
  let state: AnchoredStackState
  let pin: AnchoredPin
  let contentHeight: CGFloat
  /// Changing it runs a layout pass (deferred height changes are applied in it).
  var generation = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: proposal.width ?? 0, height: contentHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let width = bounds.width
    let ids = subviews.map { $0[AnchoredRowIDKey.self] }
    let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    let placement = MainActor.assumeIsolated {
      state.place(ids: ids, heights: heights, pin: pin)
    }
    for (index, subview) in subviews.enumerated() {
      subview.place(
        at: CGPoint(x: bounds.minX, y: bounds.minY + placement[index].y), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: placement[index].height))
    }
  }
}

/// A row's place in content coordinates after the last layout pass.
struct AnchoredSlot: Equatable {
  var minY: CGFloat
  var height: CGFloat
  var maxY: CGFloat { minY + height }
}

/// Layout memory of `AnchoredStackLayout` and the scroll geometry it anchors to. Not observed: written by
/// the layout pass and by scroll geometry callbacks, read by both.
@MainActor
final class AnchoredStackState {
  /// Content y of the ruler (the top of the visible region), from `onScrollGeometryChange`.
  var visibleTop: CGFloat = AnchoredContentSpace.base
  /// Content y of the bottom of the visible region.
  var visibleBottom: CGFloat = 0
  /// Where each row of the last pass was placed.
  private(set) var slots: [TimelineRowID: AnchoredSlot] = [:]
  /// Row order of the last pass.
  private(set) var order: [TimelineRowID] = []
  private var appliedPin = -1
  /// The row the last pass held in place, and where.
  private(set) var heldRowID: TimelineRowID?
  /// Keep every row that was placed before in its slot (its previous top and height); rows new to the
  /// window are measured. Set while the list decelerates when height changes are deferred.
  var holdsSlots = false
  /// Layout passes, for diagnostics.
  private(set) var passes = 0

  /// Content y of every row's top, for this pass.
  func place(ids: [TimelineRowID?], heights: [CGFloat], pin: AnchoredPin) -> [(y: CGFloat, height: CGFloat)] {
    passes += 1
    let count = ids.count
    guard count > 0 else { return [] }
    var reference: (index: Int, y: CGFloat)?
    if pin.generation != appliedPin, let index = ids.firstIndex(of: pin.rowID) {
      appliedPin = pin.generation
      reference = (index, pin.y)
    } else {
      reference = heldReference(ids: ids)
    }
    let (refIndex, refY) = reference ?? (0, visibleTop)
    var heights = heights
    if holdsSlots {
      for index in 0..<count {
        if let id = ids[index], let slot = slots[id] { heights[index] = slot.height }
      }
    }
    var tops = [CGFloat](repeating: 0, count: count)
    tops[refIndex] = refY
    var y = refY
    for index in stride(from: refIndex - 1, through: 0, by: -1) {
      y -= heights[index]
      tops[index] = y
    }
    y = refY
    for index in refIndex..<count {
      tops[index] = y
      y += heights[index]
    }
    var next: [TimelineRowID: AnchoredSlot] = [:]
    next.reserveCapacity(count)
    var nextOrder: [TimelineRowID] = []
    nextOrder.reserveCapacity(count)
    for index in 0..<count {
      guard let id = ids[index] else { continue }
      next[id] = AnchoredSlot(minY: tops[index], height: heights[index])
      nextOrder.append(id)
    }
    slots = next
    order = nextOrder
    heldRowID = ids[refIndex]
    return zip(tops, heights).map { ($0, $1) }
  }

  /// The top anchor of the previous pass at the current ruler, among the rows still present: the first
  /// row whose top is at or below the ruler, else the row containing it (`AnchorPicker.topAnchor`).
  private func heldReference(ids: [TimelineRowID?]) -> (index: Int, y: CGFloat)? {
    var frames: [RowFrame] = []
    var indexByID: [TimelineRowID: Int] = [:]
    for (index, id) in ids.enumerated() {
      guard let id, let slot = slots[id] else { continue }
      frames.append(RowFrame(rowID: id, minY: Double(slot.minY), height: Double(slot.height)))
      indexByID[id] = index
    }
    guard let top = AnchorPicker.topAnchor(rows: frames, rulerY: Double(visibleTop)),
      let index = indexByID[top.frame.rowID]
    else {
      // Nothing near the ruler: keep any row that was placed before.
      guard let any = frames.first, let index = indexByID[any.rowID] else { return nil }
      return (index, CGFloat(any.minY))
    }
    return (index, CGFloat(top.frame.minY))
  }

  /// The reading position from the last pass: the top anchor and its offset from the ruler.
  func topAnchor() -> TimelineAnchor? {
    let frames = order.compactMap { id in
      slots[id].map { RowFrame(rowID: id, minY: Double($0.minY), height: Double($0.height)) }
    }
    guard let top = AnchorPicker.topAnchor(rows: frames, rulerY: Double(visibleTop)) else { return nil }
    return TimelineAnchor(rowID: top.frame.rowID, offset: CGFloat(top.offset))
  }

  func slot(_ id: TimelineRowID) -> AnchoredSlot? { slots[id] }

  /// The height a row keeps while slots are held; `nil` when it is free to resize.
  func heldHeight(of id: TimelineRowID) -> CGFloat? {
    holdsSlots ? slots[id]?.height : nil
  }

  /// First and last laid-out rows with their slots.
  var edges: (first: (TimelineRowID, AnchoredSlot), last: (TimelineRowID, AnchoredSlot))? {
    guard let firstID = order.first, let lastID = order.last, let first = slots[firstID], let last = slots[lastID]
    else { return nil }
    return ((firstID, first), (lastID, last))
  }
}

/// One row of the `deferred` variant: while its slot is held, reports the slot's height and places the
/// row at its natural height inside it (the caller clips), so a height change inside the row neither
/// resizes nor re-places anything. Otherwise it is transparent.
struct HeldSlotLayout: Layout {
  let state: AnchoredStackState
  let rowID: TimelineRowID
  /// Changing it runs a layout pass (see `AnchoredStackLayout.generation`).
  var generation = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    let held = MainActor.assumeIsolated { state.heldHeight(of: rowID) }
    return CGSize(width: proposal.width ?? natural.width, height: held ?? natural.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(
        at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }
}
