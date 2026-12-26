import HomeTimeline
import NostrKit
import TimelineSources
import TimelineSpikeKit
import UIKit

/// A long press on a post opens its menu, and one on a button under it that button's (`PostMenu`). UIKit's own menu for
/// a list: its recognizers hold neither the list's pan nor a tap back.
extension CollectionTimelineController {
  func collectionView(
    _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
  ) {
    swipe?.cellLeft(cell)
  }

  /// What can be done with the post the row draws; nil for a gap, a header, a repost whose post is not stored yet, and
  /// without an account.
  func menu(of id: TimelineRowID) -> PostMenu? {
    let content = source.row(id)?.content
    let row: HomePost? =
      switch content {
      case .post(let post): post
      case .thread(let row): row.post
      default: nil
      }
    guard let writer, let row, let post = row.drawn else { return nil }
    // The opened post of a detail is not opened again.
    let isOpened = if case .thread(.opened) = content { true } else { false }
    return PostMenu(post: post, row: row.id, writer: writer, open: isOpened ? nil : openNote.handler)
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let indexPath = indexPaths.first else { return nil }
    if let menu = reactionMenu(at: point, of: indexPath, in: collectionView) { return menu }
    guard ids.indices.contains(indexPath.item), let menu = menu(of: ids[indexPath.item]) else { return nil }
    // Under the finger may be one of the buttons, which has a menu of its own.
    let cell = collectionView.cellForItem(at: indexPath)
    if let cell, let bar = PostBarAnchorView.find(in: cell.contentView),
      let place = bar.place(at: collectionView.convert(point, to: bar)), let groups = menu.groups(at: place)
    {
      let button = bar.convert(bar.symbolFrame(of: place).insetBy(dx: -10, dy: -7), to: cell)
      return UIContextMenuConfiguration(
        identifier: PartOfRow(frame: button), actionProvider: { _ in PostMenuItem.menu(groups) })
    }
    return UIContextMenuConfiguration(actionProvider: { _ in PostMenuItem.menu(menu.whole) })
  }

  /// The row as it stands, or the button the menu is for, on the list's own colour: a cell has none, and what is lifted
  /// would show what is behind it.
  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
    highlightPreviewForItemAt indexPath: IndexPath
  ) -> UITargetedPreview? {
    guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
    if let preview = chipPreview(configuration, of: cell, in: collectionView) { return preview }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .systemBackground
    return UITargetedPreview(view: cell, parameters: parameters)
  }

  /// A button or a chip goes back to its place; nil leaves the row to UIKit.
  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemAt indexPath: IndexPath
  ) -> UITargetedPreview? {
    collectionView.cellForItem(at: indexPath).flatMap { chipPreview(configuration, of: $0, in: collectionView) }
  }
}
