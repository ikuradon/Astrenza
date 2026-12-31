import NostrKit
import TimelineSources
import UIKit

/// A long press on somebody's picture lifts a card of them off the list, and one on a link card that card, each with a
/// short menu (docs/spec.md, "Long press").
extension CollectionTimelineController {
  func pressedPartMenu(
    at point: CGPoint, of cell: UICollectionViewCell, in list: UICollectionView
  ) -> UIContextMenuConfiguration? {
    let content = cell.contentView
    guard let writer, let anchor = PressAnchorView.find(at: list.convert(point, to: content), in: content),
      let part = anchor.part
    else { return nil }
    let frame = anchor.convert(anchor.bounds, to: cell)
    switch part {
    case .person(let person):
      // Read while the finger still rests: the card has its size when it opens.
      let reading = writer.glance(at: person.key).begin()
      return UIContextMenuConfiguration(
        identifier: PartOfRow(frame: frame, person: person.key),
        previewProvider: { [cardLook] in cardLook.preview(PersonCard(person: person, reading: reading)) },
        actionProvider: { [weak self] _ in
          PostMenuItem.menu(PersonMenu.card(of: person, writer: writer) { self?.openAuthor.handler($0) })
        })
    case .link(let url):
      let groups = PostMenuItem.linkCard(url, writer: writer)
      guard !groups.isEmpty else { return nil }
      return UIContextMenuConfiguration(
        identifier: PartOfRow(frame: frame, radius: 8), actionProvider: { _ in PostMenuItem.menu(groups) })
    }
  }

  /// The menu of a button under a post. Over the heart's and the repost button's stands who did it, when somebody did.
  func menu(_ groups: [[PostMenuItem]], at place: PostBarPlace, of post: EventID, in frame: CGRect)
    -> UIContextMenuConfiguration
  {
    let glance: CardReading<PostGlance>? =
      switch place {
      case .react: writer?.glance(.reactions, of: post).begin()
      case .repost: writer?.glance(.reposts, of: post).begin()
      default: nil
      }
    let card = glance.map { reading in
      { [cardLook] () -> UIViewController? in
        reading.value.flatMap { $0.isEmpty ? nil : cardLook.preview(PostGlanceCard(glance: $0)) }
      }
    }
    return UIContextMenuConfiguration(
      identifier: PartOfRow(frame: frame), previewProvider: card, actionProvider: { _ in PostMenuItem.menu(groups) })
  }

  private var cardLook: PressCardLook {
    PressCardLook(route: pictureRoute, dynamicTypeSize: dynamicTypeSize, style: traitCollection.userInterfaceStyle)
  }

  /// A tap on somebody's card opens their profile, as one on their picture does.
  func collectionView(
    _ collectionView: UICollectionView,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    guard let person = (configuration.identifier as? PartOfRow)?.person else { return }
    animator.preferredCommitStyle = .dismiss
    animator.addCompletion { [weak self] in self?.openAuthor.handler(person) }
  }
}
