import SwiftUI
import UIKit

/// Keeps a tap on the status bar from the lists under the full-screen viewer. UIKit looks for a list to scroll to its
/// top without regard to what covers it, so while they are covered none of those in the window takes the tap. It lies
/// beside the viewer, not in it: it has to give the lists back once the viewer is gone.
struct CoveredLists: UIViewRepresentable {
  let areCovered: Bool

  @MainActor
  final class Coordinator {
    /// Those that took the tap before, and take it again afterwards.
    let lists = NSHashTable<UIScrollView>.weakObjects()

    func cover(_ view: UIView) {
      if let list = view as? UIScrollView, list.scrollsToTop {
        list.scrollsToTop = false
        lists.add(list)
      }
      view.subviews.forEach(cover)
    }

    func uncover() {
      for list in lists.allObjects { list.scrollsToTop = true }
      lists.removeAllObjects()
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIView { UIView() }

  func updateUIView(_ view: UIView, context: Context) {
    if !areCovered {
      context.coordinator.uncover()
    } else if let window = view.window {
      context.coordinator.cover(window)
    }
  }

  /// The screen it is on can go while the viewer is open, and the lists under that one stay.
  static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.uncover() }
}
