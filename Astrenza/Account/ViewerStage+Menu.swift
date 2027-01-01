import UIKit

/// A long press on the picture in full screen has the menu it has in a list (`PostMenuItem.picture`), by an interaction of
/// UIKit's (decision 0009).
extension ViewerStageView: UIContextMenuInteractionDelegate {
  func offerMenu() { addInteraction(UIContextMenuInteraction(delegate: self)) }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard !isLeaving, !isHeld, let page, let address = page.media.pictureAddress, let shown = page.shown,
      shown.contains(convert(location, to: page))
    else { return nil }
    return UIContextMenuConfiguration(actionProvider: { _ in PostMenuItem.menu(PostMenuItem.picture(address)) })
  }

  /// The picture alone, and of an enlarged one what the screen shows of it.
  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
    highlightPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? { pictureAlone }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
    dismissalPreviewForItemWithIdentifier identifier: any NSCopying
  ) -> UITargetedPreview? { pictureAlone }

  private var pictureAlone: UITargetedPreview? {
    guard let page, let zoom = page.picture?.zoom, zoom.window != nil, let shown = page.shown else { return nil }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .clear
    parameters.visiblePath = UIBezierPath(rect: page.convert(shown.intersection(page.bounds), to: zoom))
    return UITargetedPreview(view: zoom, parameters: parameters)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) { isMenuOpen = true }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) { isMenuOpen = false }
}
