import HomeTimeline
import NostrKit
import TimelineSources
import UIKit

/// A long press on a chip under an opened post says who it was (docs/spec.md, "Post detail"): the first of them, each of
/// which opens their profile, and the list of all. A menu, and not the list at once: only UIKit's own keeps the finger that
/// lifts from being a tap on the chip, which would react.
extension CollectionTimelineController {
  func reactionMenu(at point: CGPoint, of indexPath: IndexPath, in list: UICollectionView)
    -> UIContextMenuConfiguration?
  {
    guard let rows = source as? PostThreadRows, let cell = list.cellForItem(at: indexPath),
      let chip = Self.chip(in: cell.contentView, at: list.convert(point, to: cell.contentView)),
      let part = chip.part
    else { return nil }
    let (first, count) = rows.people(of: part)
    guard count > 0 else { return nil }
    let names = first.map { person, profile in
      UIAction(title: NotSentSection.line(profile?.name ?? HomeKeyLabel.short(person))) { [weak self] _ in
        self?.openAuthor.handler(person)
      }
    }
    let all = UIAction(
      title: String(localized: "Show all \(count)", comment: "Opens the list of the people who did it"),
      image: UIImage(systemName: "person.2")
    ) { _ in rows.perform(.conversation(.showPeople(part))) }
    return UIContextMenuConfiguration(
      identifier: PartOfRow(frame: chip.convert(chip.bounds, to: cell)),
      actionProvider: { _ in
        UIMenu(title: Self.title(part), children: names + [UIMenu(options: .displayInline, children: [all])])
      })
  }

  private static func title(_ part: PostReactionsPart) -> String {
    switch part {
    case .reaction(let emoji): emoji == .heart ? "\u{2764}\u{FE0F}" : emoji.content
    case .reposts: String(localized: "Reposts")
    case .zaps: String(localized: "Zaps")
    }
  }

  private static func chip(in view: UIView, at point: CGPoint) -> ReactionChipAnchor.Anchor? {
    if let anchor = view as? ReactionChipAnchor.Anchor { return anchor.bounds.contains(point) ? anchor : nil }
    return view.subviews.lazy.compactMap { chip(in: $0, at: view.convert(point, to: $0)) }.first
  }

  /// A picture of the chip, or of the button under a post, that the menu is for: UIKit hides the view it lifts, which would be the whole row.
  func chipPreview(
    _ configuration: UIContextMenuConfiguration, of cell: UICollectionViewCell, in list: UICollectionView
  ) -> UITargetedPreview? {
    guard let frame = (configuration.identifier as? PartOfRow)?.frame,
      let picture = cell.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
    else { return nil }
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .systemBackground
    parameters.visiblePath = UIBezierPath(roundedRect: picture.bounds, cornerRadius: frame.height / 2)
    let centre = cell.convert(CGPoint(x: frame.midX, y: frame.midY), to: list)
    return UITargetedPreview(
      view: picture, parameters: parameters, target: UIPreviewTarget(container: list, center: centre))
  }
}

/// Where in its cell the chip or the button of an open menu is.
final class PartOfRow: NSObject, NSCopying {
  let frame: CGRect
  init(frame: CGRect) { self.frame = frame }
  func copy(with zone: NSZone? = nil) -> Any { self }
}
