import HomeTimeline
import TimelineSources
import TimelineSpikeKit
import UIKit

/// A long press on a post opens its menu (`PostMenuItem`). UIKit's own menu for a list: its recognizers hold neither the
/// list's pan nor a tap back.
extension CollectionTimelineController {
  func collectionView(
    _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
  ) {
    swipe?.cellLeft(cell)
  }

  /// The post the row draws; nil for a gap, a header, or a repost whose post is not stored yet.
  func drawnPost(_ id: TimelineRowID) -> HomePost? {
    switch source.row(id)?.content {
    case .post(let post): post.drawn
    case .thread(let row): row.post?.drawn
    default: nil
    }
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    if let indexPath = indexPaths.first, let menu = reactionMenu(at: point, of: indexPath, in: collectionView) {
      return menu
    }
    guard let writer, let index = indexPaths.first?.item, ids.indices.contains(index), let post = drawnPost(ids[index])
    else { return nil }
    return UIContextMenuConfiguration(actionProvider: { _ in
      UIMenu(
        children: PostMenuItem.groups(for: post, writer: writer).map { group in
          UIMenu(
            options: .displayInline,
            children: group.map { item in
              UIAction(
                title: item.title, image: UIImage(systemName: item.symbol),
                attributes: item.isDestructive ? .destructive : []
              ) { _ in item.perform() }
            })
        })
    })
  }

  /// The row as it stands, on the list's own colour: a cell has none, and the lifted row would show what is behind it.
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
}
