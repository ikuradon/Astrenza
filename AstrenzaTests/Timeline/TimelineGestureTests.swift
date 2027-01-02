import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The timeline list adds one gesture of its own, the swipe on a post (decision 0008), and nothing waits for it (gate
/// rule for a late pan begin, decision 0001): an app gesture
/// recognizer or failure requirement on the list or its cells could hold the list's pan back and look exactly like
/// a late UIKit pan begin, so it must not come in silently.
///
/// Failure requirements (`require(toFail:)`, a delegate's `shouldRequireFailureOf`) cannot be read back through
/// public API. They are excluded instead by the recognizers themselves: every recognizer on the list, its cells
/// and their subviews is the same as on a plain `UICollectionView` with `UIHostingConfiguration` cells and a menu built
/// here, but for the swipe's pan, whose delegate answers no failure question; so no app object can answer one, and an
/// app recognizer that another one would have to wait for does not exist.
/// A SwiftUI gesture in a row (`.onTapGesture`, `.gesture`) runs inside SwiftUI's own recognizers and adds no
/// UIKit one, so this test cannot see it: `scripts/tests/test_gesture_sources.py` keeps the app's sources free of
/// UIKit and SwiftUI gesture APIs outside the probe (checked: a tap gesture added to the cell content passes here
/// and fails there).
@MainActor
struct TimelineGestureTests {
  @Test func listAndCellsAddNoGestureRecognizer() throws {
    let simulation = ContainerSimulation(seed: 1)
    defer { simulation.tearDown() }
    let plain = PlainList()
    defer { plain.tearDown() }
    let list = simulation.collectionView
    let cells = list.visibleCells
    try #require(!cells.isEmpty)
    try #require(!plain.collectionView.visibleCells.isEmpty)

    // The controller's own view (the list's container) has none.
    #expect(simulation.controller.view.gestureRecognizers ?? [] == [])
    // The list itself: exactly UIKit's own scroll, pan and selection recognizers, with UIKit's delegates.
    let swipes = (list.gestureRecognizers ?? []).filter { $0.delegate is TimelineSwipe }
    #expect(swipes.count == 1)
    for question in [
      "gestureRecognizer:shouldRequireFailureOfGestureRecognizer:",
      "gestureRecognizer:shouldBeRequiredToFailByGestureRecognizer:",
    ] { #expect(swipes.first?.delegate?.responds(to: Selector((question))) == false, "\(question)") }
    let others = list.gestureRecognizers?.filter { !swipes.contains($0) }
    #expect(Self.signature(of: others) == Self.signature(of: plain.collectionView.gestureRecognizers))
    #expect(Self.signature(of: list.gestureRecognizers).contains { $0.hasPrefix("UIScrollViewPanGestureRecognizer ") })
    // The list's other subviews (scroll indicators, what a pull shows).
    #expect(Self.nonCellSignature(list) == Self.nonCellSignature(plain.collectionView))
    // Every cell, its content view and their subviews: what `UIHostingConfiguration` itself installs.
    let plainCell = Self.subtreeSignature(try #require(plain.collectionView.visibleCells.first))
    for cell in cells {
      #expect(Self.subtreeSignature(cell) == plainCell)
    }
    // No recognizer and no delegate anywhere in the list is a type of the app, but for the list itself, which only says
    // when it was laid out: what it answers a recognizer is UIKit's own.
    #expect(
      Self.ownMethods(of: TimelineCollectionView.self).filter { $0.localizedCaseInsensitiveContains("gesture") } == [])
    for recognizer in Self.recognizers(in: simulation.controller.view) where !swipes.contains(recognizer) {
      #expect(!Self.isAppObject(recognizer), "\(type(of: recognizer))")
      if let delegate = recognizer.delegate, delegate !== list {
        #expect(!Self.isAppObject(delegate), "\(type(of: recognizer)) delegate \(type(of: delegate))")
      }
    }
  }

  /// A cell of every row kind adds nothing either: the synthetic note, repost and gap rows, and the home timeline's
  /// text, media (one box, a grid), link, quote, content-warning, repost and gap rows. Each is scrolled into view and
  /// compared with the plain cell.
  @Test func aCellOfEveryRowKindAddsNoGestureRecognizer() throws {
    let plain = PlainList()
    defer { plain.tearDown() }
    let plainCell = Self.subtreeSignature(try #require(plain.collectionView.visibleCells.first))

    let synthetic = ContainerSimulation(seed: 1)
    defer { synthetic.tearDown() }
    var syntheticKinds: [String: TimelineRowID] = [:]
    for id in synthetic.store.rowIDs {
      guard let event = synthetic.store.event(id) else { continue }
      let kind: String
      switch event.kind {
      case .note: kind = "note"
      case .repost: kind = "repost"
      case .gap: kind = "gap"
      }
      if syntheticKinds[kind] == nil { syntheticKinds[kind] = id }
    }
    #expect(Set(syntheticKinds.keys) == ["note", "repost", "gap"])

    let author = HomeFixtures.key(1)
    let home = HomeTimelineSource(authors: [author])
    let events = HomeFixtures.everyKind(author, from: 10_000)
    home.start(events, cut: true)
    let real = ContainerSimulation(home: home)
    defer { real.tearDown() }
    let homeRows = events.filter { $0.pubkey == author }.map { HomeTimelineSource.rowID($0.id) }
    #expect(real.source.rowIDs == homeRows + [HomeTimelineSource.gapRowID])

    for (simulation, rows) in [(synthetic, Array(syntheticKinds.values)), (real, real.source.rowIDs)] {
      for id in rows {
        let cell = try #require(Self.cell(showing: id, in: simulation), "\(id)")
        #expect(Self.subtreeSignature(cell) == plainCell, "\(id)")
      }
    }
  }

  /// Scrolls the row's cell into view and returns it.
  private static func cell(showing id: TimelineRowID, in simulation: ContainerSimulation) -> UICollectionViewCell? {
    guard let index = simulation.controller.indexByID[id] else { return nil }
    let indexPath = IndexPath(item: index, section: 0)
    simulation.collectionView.scrollToItem(at: indexPath, at: .top, animated: false)
    simulation.window.layoutIfNeeded()
    return simulation.collectionView.cellForItem(at: indexPath)
  }

  /// The probe's window recognizer (only in probe runs) observes the finger and holds nothing back.
  @Test func probeFingerObserverIsPassive() {
    let observer = FingerObserver()
    let pan = UIPanGestureRecognizer()
    #expect(!observer.cancelsTouchesInView)
    #expect(!observer.delaysTouchesBegan)
    #expect(!observer.delaysTouchesEnded)
    #expect(!observer.canPrevent(pan))
    #expect(!observer.canBePrevented(by: pan))
    #expect(observer.gestureRecognizer(observer, shouldRecognizeSimultaneouslyWith: pan))
  }

  // MARK: Signatures

  private static let appBundle = Bundle(for: CollectionTimelineController.self)

  private static func isAppObject(_ object: AnyObject) -> Bool { Bundle(for: type(of: object)) == appBundle }

  /// What a class implements itself, without what it inherits.
  private static func ownMethods(of type: AnyClass) -> [String] {
    var count: UInt32 = 0
    guard let methods = class_copyMethodList(type, &count) else { return [] }
    defer { free(methods) }
    return (0..<Int(count)).map { NSStringFromSelector(method_getName(methods[$0])) }
  }

  /// One entry per recognizer: its class, its delegate's class, whether it is enabled. Sorted: order is not
  /// part of the comparison.
  private static func signature(of recognizers: [UIGestureRecognizer]?) -> [String] {
    (recognizers ?? []).map { recognizer in
      let delegate =
        recognizer.delegate.map { $0 is UICollectionView ? "UICollectionView" : String(describing: type(of: $0)) }
        ?? "nil"
      return "\(type(of: recognizer)) delegate=\(delegate) enabled=\(recognizer.isEnabled)"
    }
    .sorted()
  }

  private static func recognizers(in view: UIView) -> [UIGestureRecognizer] {
    (view.gestureRecognizers ?? []) + view.subviews.flatMap { recognizers(in: $0) }
  }

  private static func subtreeSignature(_ view: UIView) -> [String] { signature(of: recognizers(in: view)) }

  private static func nonCellSignature(_ list: UICollectionView) -> [String] {
    signature(of: list.subviews.filter { !($0 is UICollectionViewCell) }.flatMap { recognizers(in: $0) })
  }
}

/// A plain `UICollectionView` configured like the timeline's (bounce, no prefetch) with
/// `UIHostingConfiguration` cells of plain text, in a window of the same size: UIKit's and SwiftUI's own
/// recognizers, the baseline the timeline list is compared with.
@MainActor
private final class PlainList: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
  UICollectionViewDragDelegate
{
  let window: UIWindow
  let collectionView: UICollectionView
  private let registration = UICollectionView.CellRegistration<UICollectionViewCell, Int> { cell, _, item in
    cell.contentConfiguration = UIHostingConfiguration {
      Text(verbatim: "row \(item)").frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .margins(.all, 0)
    .minSize(width: 0, height: 0)
  }

  override init() {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
      preconditionFailure("the test needs the test host's window scene")
    }
    let layout = UICollectionViewFlowLayout()
    layout.itemSize = CGSize(width: ContainerSimulation.windowSize.width, height: 120)
    layout.minimumLineSpacing = 0
    collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    window = UIWindow(windowScene: scene)
    super.init()
    let controller = UIViewController()
    collectionView.frame = CGRect(origin: .zero, size: ContainerSimulation.windowSize)
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.alwaysBounceVertical = true
    collectionView.isPrefetchingEnabled = false
    collectionView.dataSource = self
    collectionView.delegate = self
    collectionView.dragDelegate = self
    collectionView.dragInteractionEnabled = true
    controller.view.addSubview(collectionView)
    window.frame = CGRect(origin: .zero, size: ContainerSimulation.windowSize)
    window.rootViewController = controller
    window.isHidden = false
    window.layoutIfNeeded()
  }

  func tearDown() {
    window.isHidden = true
    window.rootViewController = nil
  }

  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 40 }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? { nil }

  func collectionView(
    _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath
  ) -> [UIDragItem] { [] }

  func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: indexPath.item)
  }
}
