import HomeTimeline
import Resolvers
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Owns the collection view, the row order it shows, the height cache and the anchor compensation.
///
/// Every change of geometry goes through `preservingAnchor(_:)`: it records the reference row (the
/// top anchor by rule R6, `currentReference()`) and its offset from the ruler, performs the change, and moves `contentOffset` so that row is back
/// at the same offset before the frame is committed.
@MainActor
final class CollectionTimelineController: UIViewController {
  /// Where the rows, batches and restore requests come from (the spike's synthetic `TimelineStore` today).
  let source: any TimelineSource
  let mutant: CollectionTimelineMutant?
  private(set) var dynamicTypeSize: DynamicTypeSize
  private(set) var look: RowLook
  private(set) var activation: TimelineRowActivation
  /// How the screen around the list opens an author's profile, read at the tap.
  var openAuthor = TimelineOpenAuthor.none
  /// How the app shows a post's pictures full screen, read at the tap.
  var openMedia = TimelineOpenMedia.none
  /// How the screen around the list opens a post's detail, read at the tap.
  var openNote = TimelineOpenNote.none
  /// How a hashtag's tap opens its list, set by the representable.
  var openHashtag = TimelineOpenHashtag.none
  /// What the action buttons write with; the same one as long as the list lives.
  var writer: AccountWriter?
  /// How the pictures of a card come to this phone (`+PressedPart`).
  var pictureRoute: PictureRoute?
  /// What takes the tab bar away while this list moves; nil over no bar.
  var barFold: BarFold?
  private(set) var swipe: TimelineSwipe?

  /// Row order the collection view shows; follows `source.rowIDs` batch by batch.
  var ids: [TimelineRowID] = []
  var indexByID: [TimelineRowID: Int] = [:]
  let layout = TimelineStackLayout()
  private(set) var collectionView: UICollectionView?
  var heightCache: RowHeightCache?
  #if DEBUG
    var reuseMeasurement: RowHeightCache.MeasurementReuse?
  #endif
  private var cellRegistration: UICollectionView.CellRegistration<UICollectionViewCell, TimelineRowID>?
  private var applyToken: Int?
  /// Set while the controller itself changes `contentOffset`, so `scrollViewDidScroll` does not re-enter.
  var isAdjusting = false
  /// The restored row at its saved offset: the compensation reference after a relaunch restore (one that holds
  /// its position, `TimelineStore.requestRestore(_:holdsPosition:)`) until the user first
  /// touches the list or it scrolls (`restoredReferenceEnded`), so a later resolve of the restored row or of
  /// rows above it does not move it (owner requirement TL-1 b).
  var restoredReference: Reference?
  /// Rows measured before they scroll into view: this many viewport heights above and below.
  let prefetchScreens: CGFloat = 1
  let aheadFrames = DisplayLinkFrameDriver()
  private(set) lazy var aheadRest = FrameRest(aheadFrames)
  var lastAheadOffset: CGFloat = .nan
  let diagnostics = CollectionDiagnostics.fromLaunchArguments()
  /// The momentum hold's latch, which also holds while a finger pulls the list and while a refresh's band closes
  /// (`CollectionTimelineController+Hold`, `+Refresh`).
  var momentum: MomentumLatch
  /// The growth-during-momentum measurement (`-TimelineGrowthDuringMomentum`): no row's growth is held.
  var growsDuringMomentum = CollectionTimelineGrowthMeasurement.fromLaunchArguments()
  /// Test seam: the scroll state `scrollMotion` reads instead of the collection view's. `nil` in the app.
  var momentumSource: (any TimelineMomentumSource)?
  /// A Dynamic Type size, look or width that arrived during a momentum: the rebuild that re-measures every row waits
  /// for the end of the momentum like growth (`CollectionTimelineController+Hold`). Until then the cells keep
  /// the previous size and every row keeps its height.
  var heldRebuild: RowHeightCache.Key?
  /// What a finger that pulls the list does (`CollectionTimelineController+Refresh`).
  var pull: ListPull?
  /// Pull-to-refresh started and the source still shows something waiting (`CollectionTimelineController+Refresh`).
  var refreshPending = false
  /// UIKit may be animating the list back to its top while the band of a refresh closes
  /// (`noteBandReturn()`), until it reports that the list stopped (`scrollViewDidEndScrollingAnimation`,
  /// `scrollViewDidEndDecelerating`) or a touch takes the list over. Not read from the offset alone: UIKit's return is
  /// rounded to pixels and eases out, so it can reach the top a frame before its last frame, which sets the offset
  /// again and would undo a compensation made in between.
  var bandReturnRunning = false
  /// A finger was on the list at the last momentum poll (its lift is seen in the next one).
  var trackedAtLastPoll = false
  /// Whether the user scrolls the list down (towards older posts) now: the pill hides meanwhile. Shared with the
  /// SwiftUI overlay.
  var scrollDirection: TimelineScrollDirection?
  /// The part of the content inset that keeps the visible region at this view's frame under the bars
  /// (`extendUnderBars()`); the ruler is its top. A pull adds its band to the content inset while it refreshes; that
  /// part is not in here.
  private(set) var barInsets = UIEdgeInsets.zero
  /// Content offset at the last `scrollViewDidScroll`, compensations included.
  var lastScrollOffsetY: CGFloat = 0
  /// Whether the user's last move went down, towards older posts: what is ahead lies there.
  var goesDown = true
  /// The content offset the list glides to, as UIKit said when the finger was lifted (`resolveWindow()`).
  var landing: CGFloat?
  /// The end space the change running in `preservingAnchor` may need (`CollectionTimelineController+EndSpace`): a
  /// batch's structure update reserves it before UIKit reads the content size.
  var runningEndReservation: EndReservation?
  /// The last upper-half tap on a load row, until something ends it (`CollectionTimelineController+TapToken`).
  var tapToken: CollectionTapToken?
  /// The row kept in place below the posts of the fill `apply(_:)` applies now; `nil` outside that call.
  var keptBelowFill: TimelineRowID?
  /// The user went to the top of the list and has not left it: new posts scroll in (`CollectionTimelineController+Follow`).
  var followsTop = false
  /// The user moved the list, and where that move ends has not been looked at yet (`settleFollow`).
  var movedByUser = false
  /// The list's tab was tapped, and iOS takes the list to its top.
  var goesToTop = false
  /// The pill was tapped, and the jump it asked for has not placed its row yet.
  var jumpsToNewest = false
  /// The banner and the avatar of a profile's header (`+ProfileTop`), once it was laid out.
  var profileTop: ProfileTop?
  /// Test seam: how the list goes to a post it follows.
  var followMotion = FollowMotion.animated
  /// Test seam: the reason `endTapToken(_:)` drops (the `tokenSurvives` mutants of the container simulation). `nil` in
  /// the app.
  var survivingTapTokenEnd: TapTokenEnd?

  init(
    source: any TimelineSource, dynamicTypeSize: DynamicTypeSize, look: RowLook = RowLook(),
    activation: TimelineRowActivation, mutant: CollectionTimelineMutant?
  ) {
    self.source = source
    self.dynamicTypeSize = dynamicTypeSize
    self.look = look
    self.activation = activation
    self.mutant = mutant
    self.momentum = MomentumLatch(perFrame: mutant == .perFrameHold)
    super.init(nibName: nil, bundle: nil)
    layout.invalidatesHandedItems = mutant != .nearInvalidation
    layout.reportsAgainstHeldHeight = mutant != .staleContentSize
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    if let applyToken { source.removeApplyObserver(applyToken) }
    // `source.growthHold` is weak: it already reads nil if it was this controller, and a hold that another
    // controller installed on the source since then is not this controller's to clear. What this controller
    // held is released by the source's next tick (`detached`).
    stopMeasuringAhead()
    diagnostics?.write(name: source.diagnosticsName)
  }

  // MARK: View

  override func viewDidLoad() {
    super.viewDidLoad()
    let collectionView = TimelineCollectionView(frame: view.bounds, collectionViewLayout: layout)
    collectionView.laidOut = { [weak self] in self?.placeProfileTop() }
    collectionView.touched = { [weak self] in self?.wakeFrames() }
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.backgroundColor = .systemBackground
    collectionView.alwaysBounceVertical = true
    collectionView.isPrefetchingEnabled = false
    collectionView.delegate = self
    collectionView.dataSource = self
    collectionView.dragDelegate = self
    // Off by default on an iPhone.
    collectionView.dragInteractionEnabled = true
    view.addSubview(collectionView)
    self.collectionView = collectionView
    swipe = TimelineSwipe(list: self, in: collectionView)

    cellRegistration = UICollectionView.CellRegistration { [weak self] cell, _, id in
      self?.configure(cell, id: id)
    }
    ids = source.rowIDs
    rebuildIndex()
    applyToken = source.addApplyObserver { [weak self] batch in self?.apply(batch) }
    source.growthHold = self
    source.rowPlacement = self
    // A first launch: posts of slower relays would otherwise pile up above the first ones, unread.
    followsTop = source.opensAtNewest && source.readingAnchor == nil
    observeRestoreRequests()
    installPull()
    startMeasuringAhead()
    NotificationCenter.default.addObserver(
      self, selector: #selector(appDidEnterBackground), name: UIApplication.didEnterBackgroundNotification,
      object: nil)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    endTapToken(.leftScreen)
    endFollowing()
  }

  /// Runs after the collection view got its frame and before it lays out its cells, so a restore
  /// or a width change is in place before the first frame shows any row.
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    wakeFrames()
    extendUnderBars()
    guard let collectionView, collectionView.bounds.width > 0 else { return }
    let key = RowHeightCache.Key(
      dynamicTypeSize: heldRebuild?.dynamicTypeSize ?? dynamicTypeSize, look: heldRebuild?.look ?? look,
      width: collectionView.bounds.width)
    if heightCache != nil {
      rebuild(to: key)
    } else {
      heightCache = RowHeightCache(key: key, scale: view.window?.screen.scale ?? traitCollection.displayScale)
      #if DEBUG
        heightCache?.reuseMeasurement = reuseMeasurement
      #endif
      layout.setHeights(ids.map { _ in heightCache?.estimate ?? 0 })
    }
    applyPendingRestore()
    ensureMeasured()
    showLoadEnds()
    placeProfileTop()
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    // In a window now: lay out again so the collection view reaches under the bars.
    view.setNeedsLayout()
  }

  /// The collection view reaches under the bars to the window edges (content scrolls under them, as in
  /// any UIKit list, and a row leaving the visible region keeps its cell for a while). The content
  /// insets keep the visible region, and so the ruler, at this view's frame.
  private func extendUnderBars() {
    guard let collectionView else { return }
    var outset = UIEdgeInsets.zero
    if let window = view.window {
      let frame = view.convert(view.bounds, to: window)
      outset.top = max(0, frame.minY - window.bounds.minY)
      outset.bottom = max(0, window.bounds.maxY - frame.maxY)
    }
    let frame = view.bounds.inset(by: UIEdgeInsets(top: -outset.top, left: 0, bottom: -outset.bottom, right: 0))
    guard collectionView.frame != frame || barInsets != outset else { return }
    let change = { [self] in
      // A frame change sets the content offset (UIKit); that is not a user scroll (`scrollViewDidScroll`
      // would end a restored reference, and the compensation below keeps the anchor).
      isAdjusting = true
      collectionView.frame = frame
      // Keeps what a pull added to the content inset.
      var inset = collectionView.contentInset
      inset.top += outset.top - barInsets.top
      inset.bottom += outset.bottom - barInsets.bottom
      barInsets = outset
      collectionView.contentInset = inset
      collectionView.verticalScrollIndicatorInsets = outset
      isAdjusting = false
    }
    if heightCache == nil {
      change()
      setOffsetY(-outset.top)
    } else {
      endTapToken(.foreignOffset)
      preservingAnchor(change)
    }
  }

  /// Environment changes from SwiftUI (Dynamic Type size, look of the rows, row activation).
  func update(dynamicTypeSize: DynamicTypeSize, look: RowLook = RowLook(), activation: TimelineRowActivation) {
    self.activation = activation
    guard let heightCache else {
      (self.dynamicTypeSize, self.look) = (dynamicTypeSize, look)
      return
    }
    rebuild(
      to: RowHeightCache.Key(
        dynamicTypeSize: dynamicTypeSize, look: look, width: heldRebuild?.width ?? heightCache.key.width))
  }

  /// Applies a new Dynamic Type size, look or width now, or, during a momentum, a pull or while a refresh's band closes,
  /// when that hold ends (no row changes height meanwhile; `pollMomentum()` applies it in the release tick).
  func rebuild(to key: RowHeightCache.Key) {
    guard let collectionView, let heightCache else { return }
    if momentum.isHolding || isDecelerating {
      heldRebuild = key == heightCache.key ? nil : key
      if heldRebuild != nil { log("holdRebuild", detail: "\(key)") }
      return
    }
    heldRebuild = nil
    guard key != heightCache.key else { return }
    let cellsChange = key.dynamicTypeSize != dynamicTypeSize || key.look != look
    (dynamicTypeSize, look) = (key.dynamicTypeSize, key.look)
    reset(to: key)
    if cellsChange { collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems) }
  }

  /// New size, look or width: forget every height, re-measure the rows near the viewport, keep the anchor.
  private func reset(to key: RowHeightCache.Key) {
    guard let heightCache else { return }
    endTapToken(.layoutReset)
    preservingAnchor(mutable: true) {
      heightCache.reset(to: key)
      self.measureAroundReference()
      self.updateLayoutHeights()
    }
    ensureMeasured()
  }

  // MARK: Cells

  private func configure(_ cell: UICollectionViewCell, id: TimelineRowID) {
    guard let row = source.row(id) else {
      cell.contentConfiguration = nil
      return
    }
    cell.contentConfiguration = UIHostingConfiguration {
      CollectionRowContent(
        row: row, dynamicTypeSize: dynamicTypeSize, look: look, activation: activation,
        gapAction: TimelineGapAction { [weak self] id in self?.loadRowTapped(id) },
        actions: TimelineRowActions(
          perform: { [weak self] action in self?.source.perform(action) },
          openAuthor: { [weak self] author in self?.openAuthor.handler(author) },
          openMedia: { [weak self] item in self?.pictureTapped(item) },
          openNote: { [weak self] post, hints in self?.openNote.handler(post, hints) },
          openHashtag: { [weak self] hashtag in self?.openHashtag.handler(hashtag) }),
        writer: writer, firstPosts: source.pulls?.first
      )
      // The cell is exactly the measured height; keep the row at its top in any case.
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .margins(.all, 0)
    .minSize(width: 0, height: 0)
  }

  func dequeueCell(for indexPath: IndexPath) -> UICollectionViewCell {
    guard let collectionView, let cellRegistration else { return UICollectionViewCell() }
    return collectionView.dequeueConfiguredReusableCell(
      using: cellRegistration, for: indexPath, item: ids[indexPath.item])
  }

  // MARK: Model mirror

  func rebuildIndex() {
    indexByID.removeAll(keepingCapacity: true)
    for (index, id) in ids.enumerated() { indexByID[id] = index }
  }

  /// Records a diagnostics event (only with `-TimelineCollectionDiagnostics YES`).
  func log(_ kind: String, delta: CGFloat? = nil, rows: [TimelineRowID]? = nil, detail: String? = nil) {
    diagnostics?.record(
      kind, frame: source.currentTime, scrollView: collectionView, delta: delta.map(Double.init),
      rows: rows?.map(\.rawValue), detail: detail)
  }

  /// Pushes cached or estimated heights for every row into the layout.
  func updateLayoutHeights() {
    guard let heightCache else { return }
    layout.setHeights(ids.map { heightCache.height($0) })
  }
}

extension CollectionTimelineController: UICollectionViewDataSource {
  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    ids.count
  }

  func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    dequeueCell(for: indexPath)
  }
}
