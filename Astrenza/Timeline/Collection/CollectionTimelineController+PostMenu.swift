import HomeTimeline
import NostrKit
import TimelineSources
import TimelineSpikeKit
import UIKit

/// A long press on a post opens its menu, and one on a button under it that button's (`PostMenu`); somebody's picture, a
/// picture of the post and a link card have theirs (`+PressedPart`). UIKit's own menu for a list: its recognizers hold
/// neither the list's pan nor a tap back.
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
    guard let writer, let row = post(in: content), let post = row.drawn else { return nil }
    // The opened post of a detail is not opened again.
    let isOpened = if case .thread(let row) = content { row.isOpened } else { false }
    let open: @MainActor (PostName) -> Void = { [openNote] in openNote.handler($0, nil) }
    return PostMenu(
      post: post, row: row.id, repostMoment: row.repostMoment, writer: writer, open: isOpened ? nil : open
    ) { [weak self] in self?.source.perform($0) }
  }

  private func post(in content: TimelineRowContent?) -> HomePost? {
    switch content {
    case .post(let post): post
    case .thread(let row): row.post
    default: nil
    }
  }

  /// What a row without a post of its own offers: one of Mentions what its people wrote around then, and one in place of
  /// a post the app cannot draw that event.
  func bareMenu(of id: TimelineRowID) -> [[PostMenuItem]] {
    let row = post(in: source.row(id)?.content)
    let moments = row?.mute.isOneLine == true ? [] : row?.activityMoments ?? []
    let entries = PostMenuItem.around(moments, writer: writer)
    return (entries.isEmpty ? [] : [entries]) + (undrawnEvent(in: id) ?? [])
  }

  /// With a tap on a row of Mentions, lifted, that opens the post it tells of, as one beside its words does.
  private func bareMenu(at id: TimelineRowID) -> UIContextMenuConfiguration? {
    let groups = bareMenu(of: id)
    guard !groups.isEmpty else { return nil }
    let row = post(in: source.row(id)?.content).flatMap { $0.activity == nil ? nil : $0 }
    let card = row.map { row in
      PressedCard { [openNote, openAuthor] in
        if let post = row.card?.name { openNote.handler(post, nil) } else { openAuthor.handler(row.author) }
      }
    }
    return UIContextMenuConfiguration(identifier: card, actionProvider: { _ in PostMenuItem.menu(groups) })
  }

  /// Of a repost, or a place in a conversation, whose post the app cannot draw.
  private func undrawnEvent(in id: TimelineRowID) -> [[PostMenuItem]]? {
    guard let writer else { return nil }
    let content = source.row(id)?.content
    let place = if case .thread(let row) = content { row.place?.entry } else { nil as PostThread.Entry? }
    if case .unsupported = place?.missing, let place {
      return PostMenu.event(place.id, row: place.id, writer: writer)
    }
    guard let row = post(in: content), row.drawn == nil, let undrawn = row.undrawn else { return nil }
    return PostMenu.event(undrawn, row: row.id, writer: writer)
  }

  func collectionView(
    _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let indexPath = indexPaths.first else { return nil }
    if let menu = reactionMenu(at: point, of: indexPath, in: collectionView) { return menu }
    if let cell = collectionView.cellForItem(at: indexPath),
      let menu = pressedPartMenu(at: point, of: cell, in: collectionView)
    {
      return menu
    }
    guard ids.indices.contains(indexPath.item) else { return nil }
    guard let menu = menu(of: ids[indexPath.item]) else { return bareMenu(at: ids[indexPath.item]) }
    // Under the finger may be one of the buttons, which has a menu of its own.
    let cell = collectionView.cellForItem(at: indexPath)
    if let cell, let bar = PostBarAnchorView.find(in: cell.contentView),
      let place = bar.place(at: collectionView.convert(point, to: bar)), let groups = menu.groups(at: place)
    {
      let button = bar.convert(bar.symbolFrame(of: place).insetBy(dx: -10, dy: -7), to: cell)
      return self.menu(groups, at: place, of: menu.post.id, in: button)
    }
    // The opened post has its buttons in every look.
    let hasButtons = look.buttons == .shown || menu.open == nil
    return UIContextMenuConfiguration(
      identifier: PressedCard(open: opens(menu, in: ids[indexPath.item])),
      actionProvider: { _ in PostMenuItem.menu(hasButtons ? menu.whole : menu.alone) })
  }

  /// What a tap on a lifted row opens; nil where that is open. A quote of an opened post is a row of its own: it opens
  /// the quoted post, unless it says "Muted".
  private func opens(_ menu: PostMenu, in id: TimelineRowID) -> (@MainActor () -> Void)? {
    if case .thread(.card(_, let card)) = source.row(id)?.content {
      guard card.card?.isDimmed != true, let quoted = card.quotedPost?.name else { return nil }
      return { [weak self] in self?.openNote.handler(quoted, nil) }
    }
    guard let open = menu.open else { return nil }
    return { [name = menu.post.name] in open(name) }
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
