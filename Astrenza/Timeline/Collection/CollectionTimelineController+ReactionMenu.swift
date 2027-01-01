import HomeTimeline
import NostrKit
import TimelineSources
import UIKit

/// A long press on a chip under an opened post says who it was (docs/spec.md, "Post detail"): the first of them, each of
/// which opens their profile, and the list of all, and for a custom emoji leads to the set it is from. A menu, and not the
/// list at once: only UIKit's own keeps the finger that lifts from being a tap on the chip, which would react.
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
    let set = rows.emojiSet(of: part).map { address, maker in
      UIAction(
        title: String(
          localized: "Emoji set of \(NotSentSection.line(maker?.name ?? HomeKeyLabel.short(address.pubkey)))"),
        image: UIImage(systemName: "face.smiling")
      ) { _ in rows.perform(.conversation(.showEmojiSet(address))) }
    }
    return UIContextMenuConfiguration(
      identifier: PartOfRow(frame: chip.convert(chip.bounds, to: cell)),
      actionProvider: { _ in
        UIMenu(
          title: Self.title(part),
          children: names + [UIMenu(options: .displayInline, children: [all, set].compactMap(\.self))])
      })
  }

  private static func title(_ part: PostReactionsPart) -> String {
    switch part {
    // Its name is a key, which nobody can read: the chip shows the picture.
    case .reaction(let emoji) where emoji.custom?.person != nil: ""
    case .reaction(let emoji): emoji == .heart ? "\u{2764}\u{FE0F}" : emoji.content
    case .reposts: String(localized: "Reposts")
    case .zaps: String(localized: "Zaps")
    }
  }

  private static func chip(in view: UIView, at point: CGPoint) -> ReactionChipAnchor.Anchor? {
    if let anchor = view as? ReactionChipAnchor.Anchor { return anchor.bounds.contains(point) ? anchor : nil }
    return view.subviews.lazy.compactMap { chip(in: $0, at: view.convert(point, to: $0)) }.first
  }

  /// A picture of the chip, or of another part of a row, that the menu is for: UIKit hides the view it lifts, which would
  /// be the whole row.
  func chipPreview(
    _ configuration: UIContextMenuConfiguration, of cell: UICollectionViewCell, in list: UICollectionView
  ) -> UITargetedPreview? {
    guard let part = configuration.identifier as? PartOfRow,
      let picture = cell.resizableSnapshotView(from: part.frame, afterScreenUpdates: false, withCapInsets: .zero)
    else { return nil }
    let frame = part.frame
    let parameters = UIPreviewParameters()
    parameters.backgroundColor = .systemBackground
    parameters.visiblePath = UIBezierPath(roundedRect: picture.bounds, cornerRadius: part.radius)
    let centre = cell.convert(CGPoint(x: frame.midX, y: frame.midY), to: list)
    return UITargetedPreview(
      view: picture, parameters: parameters, target: UIPreviewTarget(container: list, center: centre))
  }
}

/// Where in its cell the chip, the button or another part of a row is whose menu is open.
final class PartOfRow: NSObject, NSCopying {
  let frame: CGRect
  /// Of its corners.
  let radius: CGFloat
  /// Whose picture it is.
  let person: PublicKey?

  init(frame: CGRect, radius: CGFloat? = nil, person: PublicKey? = nil) {
    (self.frame, self.radius, self.person) = (frame, radius ?? frame.height / 2, person)
  }

  func copy(with zone: NSZone? = nil) -> Any { self }
}
