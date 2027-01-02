import HomeTimeline
import SwiftUI
import UIKit

/// Where a post is in a list SwiftUI draws, for the long press on it (`ListedPostMenus`). It lies behind the row and
/// takes no touch.
struct ListedPostMark: UIViewRepresentable {
  let post: HomePost

  func makeUIView(context: Context) -> ListedPostMarkView { ListedPostMarkView() }

  func updateUIView(_ view: ListedPostMarkView, context: Context) { view.post = post }
}

/// What a row that is no post offers: its menu, made when it opens, and what a tap on the lifted row opens.
struct ListedMenu {
  let groups: @MainActor () -> [[PostMenuItem]]
  let open: @MainActor () -> Void
}

/// Where such a row is.
struct ListedMenuMark: UIViewRepresentable {
  let menu: ListedMenu

  func makeUIView(context: Context) -> ListedPostMarkView { ListedPostMarkView() }

  func updateUIView(_ view: ListedPostMarkView, context: Context) { view.menu = menu }
}

final class ListedPostMarkView: UIView {
  fileprivate(set) var post: HomePost?
  fileprivate(set) var menu: ListedMenu?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// The mark at `point`, in the coordinates of `view`.
  static func find(at point: CGPoint, in view: UIView) -> ListedPostMarkView? {
    if let mark = view as? ListedPostMarkView { return mark.bounds.contains(point) ? mark : nil }
    return view.subviews.lazy.compactMap { find(at: view.convert(point, to: $0), in: $0) }.first
  }
}

/// The long press on a post in a list SwiftUI draws (docs/spec.md, "Long press"), and on a row with a `ListedMenu`: one
/// menu of UIKit's for the whole list. A `.contextMenu` of each row would tell nobody of a tap on what it lifted.
struct ListedPostMenus: UIViewRepresentable {
  var writer: AccountWriter?
  var actions = TimelineRowActions.none

  func makeUIView(context: Context) -> FinderView { FinderView() }

  func updateUIView(_ view: FinderView, context: Context) {
    (view.writer, view.actions) = (writer, actions)
    view.find()
  }

  static func dismantleUIView(_ view: FinderView, coordinator: ()) { view.leave() }

  final class FinderView: UIView, UIContextMenuInteractionDelegate {
    var writer: AccountWriter?
    var actions = TimelineRowActions.none
    private weak var list: UICollectionView?
    private lazy var interaction = UIContextMenuInteraction(delegate: self)
    /// The row the menu is for.
    private weak var lifted: UICollectionViewCell?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      isUserInteractionEnabled = false
      find()
    }

    /// Once this update is over: SwiftUI makes the list in it.
    func find() {
      Task { [weak self] in
        guard let self, let list = listAround(), list !== self.list else { return }
        leave()
        self.list = list
        list.addInteraction(interaction)
      }
    }

    func leave() { list?.removeInteraction(interaction) }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let list, let cell = list.indexPathForItem(at: location).flatMap(list.cellForItem),
        let mark = ListedPostMarkView.find(at: list.convert(location, to: cell), in: cell)
      else { return nil }
      lifted = cell
      if let menu = mark.menu {
        return UIContextMenuConfiguration(
          identifier: PressedCard(open: menu.open), actionProvider: { _ in PostMenuItem.menu(menu.groups()) })
      }
      guard let writer, let row = mark.post, let post = row.drawn else { return nil }
      let menu = PostMenu(
        post: post, row: row.id, repostMoment: row.repostMoment, writer: writer,
        open: { [actions] in actions.openNote($0) }, perform: actions.perform)
      return UIContextMenuConfiguration(
        identifier: PressedCard { [actions] in actions.openNote(post.name) },
        actionProvider: { _ in PostMenuItem.menu(menu.alone) })
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? { preview }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? { preview }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
      animator: any UIContextMenuInteractionCommitAnimating
    ) {
      PressedCard.open(configuration, animator)
    }

    /// The row as it stands, on the list's own colour. Nil once it is gone: a preview of what is in no window ends the
    /// app.
    private var preview: UITargetedPreview? {
      guard let lifted, lifted.window != nil else { return nil }
      let parameters = UIPreviewParameters()
      parameters.backgroundColor = .systemBackground
      return UITargetedPreview(view: lifted, parameters: parameters)
    }
  }
}
