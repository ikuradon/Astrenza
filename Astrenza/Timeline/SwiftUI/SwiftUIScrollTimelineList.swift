import SwiftUI
import TimelineSpikeKit

/// The `.swiftUI` implementation. Pure SwiftUI API (no UIKit view or scroll view access).
///
/// Variant `anchored`: a `ScrollView` whose content is `AnchoredStackLayout`, a custom layout
/// over a window of rows that keeps the reading anchor fixed in content coordinates (see
/// `AnchoredTimelineList`). Variant `lazy` (`-TimelineSwiftUIVariant lazy`): `LazyVStack` with
/// `ScrollPosition` compensation after layout, the plan's first candidate, kept for the comparison.
/// On this branch the default is variant `deferred` (`anchored` with height changes deferred while the
/// list decelerates), so the candidate gate judges it.
struct SwiftUIScrollTimelineList: View {
  let store: TimelineStore

  var body: some View {
    switch SwiftUITimelineVariant.current {
    case .anchored: AnchoredTimelineList(store: store)
    case .deferred: AnchoredTimelineList(store: store, defersWhileDecelerating: true)
    case .lazy: SwiftUILazyTimelineList(store: store)
    case .lazyNative: SwiftUILazyTimelineList(store: store, compensates: false)
    }
  }
}

enum SwiftUITimelineVariant: String {
  case anchored
  /// `anchored`, and height changes wait while the list decelerates (see `AnchoredTimelineList`).
  case deferred
  case lazy
  case lazyNative

  static var current: SwiftUITimelineVariant {
    UserDefaults.standard.string(forKey: "TimelineSwiftUIVariant").flatMap(Self.init(rawValue:)) ?? .deferred
  }
}

/// Fixed virtual content space of the anchored list.
enum AnchoredContentSpace {
  /// Height of the scroll content.
  static let height: CGFloat = 400_000
  /// Content y of the ruler after a jump or a rebase.
  static let base: CGFloat = 200_000
  /// Rebase (idle only) when the ruler drifts farther than this from `base`.
  static let rebaseDistance: CGFloat = 120_000
  /// Rows kept laid out beyond the visible region, in points, before the window is moved.
  static let margin: CGFloat = 500
  /// Rows of the window above and below the top anchor after a move.
  static let rowsAbove = 14
  static let rowsBelow = 28
}

/// Rows the anchored list lays out, by id (ids survive inserts and gap loads), and the next pin.
@MainActor @Observable
final class AnchoredWindow {
  private(set) var firstID: TimelineRowID?
  private(set) var lastID: TimelineRowID?
  private(set) var pin: AnchoredPin
  /// Bumped to run a layout pass without any other change.
  private(set) var layoutGeneration = 0

  init(store: TimelineStore, anchor: TimelineAnchor?) {
    let rowID = anchor?.rowID ?? store.rows.first?.id ?? TimelineRowID("")
    pin = AnchoredPin(rowID: rowID, y: AnchoredContentSpace.base + (anchor?.offset ?? 0), generation: 0)
    center(on: rowID, in: store)
  }

  func rows(in store: TimelineStore) -> ArraySlice<TimelineRowModel> {
    let rows = store.rows
    guard !rows.isEmpty else { return [] }
    let lower = firstID.flatMap(store.index(of:)) ?? 0
    let upper = lastID.flatMap(store.index(of:)) ?? min(rows.count - 1, lower + AnchoredContentSpace.rowsBelow)
    guard lower <= upper else { return rows[lower...lower] }
    return rows[lower...upper]
  }

  /// Lays out `rowsAbove` rows above and `rowsBelow` rows below `rowID`.
  func center(on rowID: TimelineRowID, in store: TimelineStore) {
    let rows = store.rows
    guard !rows.isEmpty else { return }
    let index = store.index(of: rowID) ?? 0
    let lower = max(0, index - AnchoredContentSpace.rowsAbove)
    let upper = min(rows.count - 1, index + AnchoredContentSpace.rowsBelow)
    if firstID != rows[lower].id { firstID = rows[lower].id }
    if lastID != rows[upper].id { lastID = rows[upper].id }
  }

  func relayout() {
    layoutGeneration += 1
  }

  /// Puts `rowID`'s top at content y `y` in the next layout pass.
  func pin(_ rowID: TimelineRowID, at y: CGFloat) {
    pin = AnchoredPin(rowID: rowID, y: y, generation: pin.generation + 1)
  }
}

/// `ScrollView` + `AnchoredStackLayout` over a window of rows.
///
/// - Height changes, top inserts and gap loads: handled inside the layout pass (the anchor keeps its
///   content y), so the scroll offset is never corrected and drags and decelerations are not touched.
/// - Scripted scroll: `ScrollPosition.scrollTo(y:)` in the store's apply observer, relative to the
///   offset tracked by `onScrollGeometryChange`, in the same update as the batch.
/// - Restore: the restored row is pinned at `base + offset` and the initial scroll position is `base`,
///   both before the first frame; a later request (jump) pins and scrolls in one transaction.
/// - The window of laid-out rows moves when the visible region nears its edges; rows that enter or
///   leave it do not move the anchor.
struct AnchoredTimelineList: View {
  let store: TimelineStore
  /// While the list decelerates, every laid-out row keeps its slot and height changes wait for the first
  /// layout pass after the deceleration ends or a touch begins (a grown row is clipped to its old slot
  /// meanwhile). Drags do not defer. SwiftUI's `ScrollView` skips one deceleration frame after every pass that re-places
  /// its content, so applying a change mid-fling stutters.
  var defersWhileDecelerating = false
  @State private var position: ScrollPosition
  @State private var window: AnchoredWindow
  @State private var layoutState = AnchoredStackState()
  @State private var tracker = AnchoredScrollTracker()

  init(store: TimelineStore, defersWhileDecelerating: Bool = false) {
    self.store = store
    self.defersWhileDecelerating = defersWhileDecelerating
    _window = State(initialValue: AnchoredWindow(store: store, anchor: store.pendingRestore))
    _position = State(initialValue: ScrollPosition(y: AnchoredContentSpace.base))
  }

  var body: some View {
    ScrollView {
      AnchoredStackLayout(
        state: layoutState, pin: window.pin, contentHeight: AnchoredContentSpace.height,
        generation: window.layoutGeneration
      ) {
        ForEach(window.rows(in: store)) { row in
          rowView(row)
            .layoutValue(key: AnchoredRowIDKey.self, value: row.id)
        }
      }
      // Height changes and inserts are never animated.
      .transaction { $0.disablesAnimations = true }
    }
    .scrollPosition($position)
    .onScrollGeometryChange(for: AnchoredScrollGeometry.self) { geometry in
      AnchoredScrollGeometry(
        top: geometry.contentOffset.y + geometry.contentInsets.top,
        bottom: geometry.contentOffset.y + geometry.containerSize.height - geometry.contentInsets.bottom)
    } action: { _, geometry in
      layoutState.visibleTop = geometry.top
      layoutState.visibleBottom = geometry.bottom
      tracker.offsetY = geometry.top
      moveWindowIfNeeded()
    }
    .onScrollPhaseChange { _, phase in
      tracker.phase = phase
      updateDeferral(phase)
      if phase == .idle {
        rebaseIfNeeded()
        reportReadingAnchor()
      }
    }
    .onChange(of: store.pendingRestore) { _, anchor in
      guard let anchor else { return }
      jump(to: anchor)
    }
    .onAppear {
      tracker.observer = store.addApplyObserver { batch in apply(batch) }
      if let anchor = store.pendingRestore, anchor.rowID == window.pin.rowID {
        // Applied by the initial pin and scroll position, before the first frame.
        store.readingAnchor = anchor
        store.didRestore()
      }
    }
    .onDisappear {
      if let token = tracker.observer { store.removeApplyObserver(token) }
      tracker.observer = nil
    }
    .accessibilityIdentifier("timeline.list")
  }

  @ViewBuilder
  private func rowView(_ row: TimelineRowModel) -> some View {
    let content = VStack(spacing: 0) {
      TimelineRowView(row: row)
      Divider()
    }
    if defersWhileDecelerating {
      // A deferred row stays clipped to its slot until the change is applied.
      HeldSlotLayout(state: layoutState, rowID: row.id, generation: window.layoutGeneration) { content }
        .clipped()
    } else {
      content
    }
  }

  // MARK: Batches and scripted scroll

  private func apply(_ batch: TimelineApplyBatch) {
    if !batch.scrollRequests.isEmpty {
      scroll(to: tracker.offsetY + batch.scrollDelta)
      for request in batch.scrollRequests { store.didApplyScroll(request.id) }
    }
    if batch.changesLayout || !batch.scrollRequests.isEmpty {
      // After this update's layout pass: keep the window covering and the reading position current.
      Task { @MainActor in
        moveWindowIfNeeded()
        if tracker.phase == .idle { reportReadingAnchor() }
      }
    }
  }

  private func scroll(to y: CGFloat) {
    tracker.offsetY = y
    // The layout pass of this update anchors to the new ruler.
    let height = layoutState.visibleBottom - layoutState.visibleTop
    layoutState.visibleTop = y
    layoutState.visibleBottom = y + height
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { position.scrollTo(y: y) }
  }

  /// Holds slots while decelerating; when the deceleration ends, applies the waiting changes in one pass
  /// (anchored like any other change).
  private func updateDeferral(_ phase: ScrollPhase) {
    guard defersWhileDecelerating else { return }
    let holds = phase == .decelerating
    guard holds != layoutState.holdsSlots else { return }
    layoutState.holdsSlots = holds
    if !holds {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { window.relayout() }
    }
  }

  // MARK: Window

  private func moveWindowIfNeeded() {
    guard let edges = layoutState.edges else { return }
    let rows = store.rows
    let margin = AnchoredContentSpace.margin
    let needsAbove = edges.first.0 != rows.first?.id && edges.first.1.minY > layoutState.visibleTop - margin
    let needsBelow = edges.last.0 != rows.last?.id && edges.last.1.maxY < layoutState.visibleBottom + margin
    let tooFarAbove = edges.first.1.maxY < layoutState.visibleTop - 3 * margin
    let tooFarBelow = edges.last.1.minY > layoutState.visibleBottom + 3 * margin
    let count = (store.index(of: edges.last.0) ?? 0) - (store.index(of: edges.first.0) ?? 0) + 1
    let tooMany = count > 2 * (AnchoredContentSpace.rowsAbove + AnchoredContentSpace.rowsBelow)
    guard needsAbove || needsBelow || ((tooFarAbove || tooFarBelow) && tooMany) else { return }
    guard let anchor = layoutState.topAnchor() else { return }
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { window.center(on: anchor.rowID, in: store) }
  }

  // MARK: Restore and rebase

  /// Pins `anchor` at `base + offset` and scrolls to `base` in one transaction.
  private func jump(to anchor: TimelineAnchor) {
    let base = AnchoredContentSpace.base
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      window.center(on: anchor.rowID, in: store)
      window.pin(anchor.rowID, at: base + anchor.offset)
      scroll(to: base)
    }
    store.readingAnchor = anchor
    store.didRestore()
  }

  /// Keeps the content coordinates bounded: when the list is at rest far from `base`, moves the content
  /// and the scroll offset together (one transaction) so the reading position does not change.
  private func rebaseIfNeeded() {
    guard abs(layoutState.visibleTop - AnchoredContentSpace.base) > AnchoredContentSpace.rebaseDistance,
      let anchor = layoutState.topAnchor()
    else { return }
    jumpKeepingReadingPosition(anchor)
  }

  private func jumpKeepingReadingPosition(_ anchor: TimelineAnchor) {
    let base = AnchoredContentSpace.base
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      window.pin(anchor.rowID, at: base + anchor.offset)
      scroll(to: base)
    }
  }

  private func reportReadingAnchor() {
    if let anchor = layoutState.topAnchor() { store.readingAnchor = anchor }
  }
}

struct AnchoredScrollGeometry: Equatable {
  var top: CGFloat
  var bottom: CGFloat
}

/// Scroll state the anchored list tracks without re-rendering (not observed).
@MainActor
private final class AnchoredScrollTracker {
  var offsetY: CGFloat = AnchoredContentSpace.base
  var phase = ScrollPhase.idle
  var observer: Int?
}
