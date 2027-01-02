import SwiftUI
import TimelineSources
import UIKit

extension View {
  /// Lets this list, one that SwiftUI draws, be pulled as the timelines are (`ListPull`). In place of `.refreshable`,
  /// whose control starts while the finger is still down. It comes after the list's `accessibilityIdentifier`, which
  /// would name what stands behind the list too.
  /// `relays`: whom a pull waits for, when it is known. `taps`: of the tab whose first screen it is.
  func refreshesOnPull(
    telling relays: RelayWait? = nil, taps: TabTaps? = nil, _ refresh: @escaping @MainActor () async -> Void
  ) -> some View {
    modifier(PulledList(relays: relays, taps: taps, refresh: refresh))
  }
}

private struct PulledList: ViewModifier {
  let relays: RelayWait?
  let taps: TabTaps?
  let refresh: @MainActor () async -> Void
  @State private var pulled = PullTarget()

  func body(content: Content) -> some View {
    content
      .background { ListFinder(target: pulled, relays: relays, taps: taps, refresh: refresh).accessibilityHidden(true) }
      .overlay(alignment: .top) { RefreshElement { pulled.pull?.run() } }
  }
}

/// The pull of the list that a view over it speaks to.
@MainActor
final class PullTarget {
  weak var pull: ListPull?
}

/// "Refresh" for whoever cannot pull: VoiceOver finds it before the list. Nobody sees it, and it takes no touch.
struct RefreshElement: View {
  let refresh: () -> Void

  var body: some View {
    Color.clear
      .frame(height: 8)
      .allowsHitTesting(false)
      .accessibilityElement()
      .accessibilityLabel("Refresh")
      .accessibilityAddTraits(.isButton)
      .accessibilitySortPriority(1)
      .accessibilityIdentifier("list.refresh")
      .accessibilityAction {
        // What came of it is said at the end (`PullLine`).
        AccessibilityNotification.Announcement(String(localized: "Loading")).post()
        refresh()
      }
  }
}

/// SwiftUI hands nobody the view behind its list. It is looked for in the views around this one, which lies behind it.
private struct ListFinder: UIViewRepresentable {
  let target: PullTarget
  let relays: RelayWait?
  let taps: TabTaps?
  let refresh: @MainActor () async -> Void

  func makeUIView(context: Context) -> FinderView { FinderView() }

  func updateUIView(_ view: FinderView, context: Context) {
    (view.target, view.relays, view.taps, view.refresh) = (target, relays, taps, refresh)
    taps?.list = view
    view.find()
  }

  static func dismantleUIView(_ view: FinderView, coordinator: ()) { view.pull?.leave() }

  final class FinderView: UIView, ListOfTab {
    weak var target: PullTarget?
    var relays: RelayWait?
    weak var taps: TabTaps?
    var refresh: @MainActor () async -> Void = {}
    private(set) var pull: ListPull?
    private weak var list: UICollectionView?
    private var watch: NSKeyValueObservation?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      isUserInteractionEnabled = false
      find()
    }

    /// Once this update is over: SwiftUI makes the list in it.
    func find() {
      Task { [weak self] in
        guard let self, let list = listAround(), list !== self.list else { return }
        pull?.leave()
        self.list = list
        let pull = ListPull(list) { [weak self] in self?.run() }
        pull.relays = relays
        self.pull = pull
        target?.pull = pull
        taps?.left = nil
        watch = list.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.moved() } }
        // In a sheet a finger that draws a list down at its top moves the sheet. UIKit leaves it to a list with a refresh
        // control, so this one has one, which stands nowhere and does nothing.
        let control = UIRefreshControl()
        list.refreshControl = control
        control.removeFromSuperview()
      }
    }

    func tabTapped() {
      guard let list, let taps else { return }
      guard !Self.isAtTop(list) else {
        // The place stays for a tap on the way there. A finger that moves the list ends it.
        if let place = taps.left { scroll(list, to: place) }
        return
      }
      // Tapped again on the way, it stays the place it was left at.
      if taps.left == nil || !list.isScrollAnimating { taps.left = list.contentOffset.y }
      // iOS does it for some lists only: under the field of Search it leaves the list where it is.
      scroll(list, to: Self.top(of: list))
    }

    /// A finger took the list elsewhere: the reader goes on from there.
    private func moved() {
      guard let list, list.isTracking, !Self.isAtTop(list) else { return }
      taps?.left = nil
    }

    /// After the tap, in which iOS may take the list to its top.
    private func scroll(_ list: UICollectionView, to place: CGFloat) {
      Task {
        let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
        list.setContentOffset(
          CGPoint(x: list.contentOffset.x, y: max(Self.top(of: list), min(place, end))),
          animated: !UIAccessibility.isReduceMotionEnabled)
      }
    }

    private static func top(of list: UICollectionView) -> CGFloat { -list.adjustedContentInset.top }

    private static func isAtTop(_ list: UICollectionView) -> Bool { list.contentOffset.y <= top(of: list) + 1 }

    private func run() {
      Task { [refresh, pull] in
        await refresh()
        await pull?.endOnceLetGo()
      }
    }
  }
}

extension UIView {
  /// The list SwiftUI draws in front of this view, or around it.
  func listAround() -> UICollectionView? {
    var around = superview
    while let view = around {
      if let list = Self.list(in: view) { return list }
      // Beyond the screen's own view another one's list could be found.
      around = view.next is UIViewController ? nil : view.superview
    }
    return nil
  }

  private static func list(in view: UIView) -> UICollectionView? {
    if let list = view as? UICollectionView { return list }
    return view.subviews.lazy.compactMap(list).first
  }
}
