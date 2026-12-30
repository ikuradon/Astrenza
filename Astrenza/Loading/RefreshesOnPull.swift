import SwiftUI
import TimelineSources
import UIKit

extension View {
  /// Lets this list, one that SwiftUI draws, be pulled as the timelines are (`ListPull`). In place of `.refreshable`,
  /// whose control starts while the finger is still down. It comes after the list's `accessibilityIdentifier`, which
  /// would name what stands behind the list too.
  /// `relays`: whom a pull waits for, when it is known.
  func refreshesOnPull(telling relays: RelayWait? = nil, _ refresh: @escaping @MainActor () async -> Void) -> some View
  {
    modifier(PulledList(relays: relays, refresh: refresh))
  }
}

private struct PulledList: ViewModifier {
  let relays: RelayWait?
  let refresh: @MainActor () async -> Void
  @State private var pulled = PullTarget()

  func body(content: Content) -> some View {
    content
      .background { ListFinder(target: pulled, relays: relays, refresh: refresh).accessibilityHidden(true) }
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
  let refresh: @MainActor () async -> Void

  func makeUIView(context: Context) -> FinderView { FinderView() }

  func updateUIView(_ view: FinderView, context: Context) {
    (view.target, view.relays, view.refresh) = (target, relays, refresh)
    view.find()
  }

  static func dismantleUIView(_ view: FinderView, coordinator: ()) { view.pull?.leave() }

  final class FinderView: UIView {
    weak var target: PullTarget?
    var relays: RelayWait?
    var refresh: @MainActor () async -> Void = {}
    private(set) var pull: ListPull?
    private weak var list: UICollectionView?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      isUserInteractionEnabled = false
      find()
    }

    /// Once this update is over: SwiftUI makes the list in it.
    func find() {
      Task { [weak self] in
        guard let self, let list = around(), list !== self.list else { return }
        pull?.leave()
        self.list = list
        let pull = ListPull(list) { [weak self] in self?.run() }
        pull.relays = relays
        self.pull = pull
        target?.pull = pull
        // In a sheet a finger that draws a list down at its top moves the sheet. UIKit leaves it to a list with a refresh
        // control, so this one has one, which stands nowhere and does nothing.
        let control = UIRefreshControl()
        list.refreshControl = control
        control.removeFromSuperview()
      }
    }

    private func run() {
      Task { [refresh, pull] in
        await refresh()
        await pull?.endOnceLetGo()
      }
    }

    private func around() -> UICollectionView? {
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
}
