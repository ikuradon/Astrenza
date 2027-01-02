import AstrenzaDesign
import NostrKit
import TimelineSources
import UIKit

/// A long press on somebody's picture lifts a card of them off the list, and one on a link card or a picture of a post
/// that one, each with a short menu (docs/spec.md, "Long press"). Every menu of the list says what a tap on its card
/// opens (`PressedCard`).
extension CollectionTimelineController {
  func pressedPartMenu(
    at point: CGPoint, of cell: UICollectionViewCell, in list: UICollectionView
  ) -> UIContextMenuConfiguration? {
    let content = cell.contentView
    guard let anchor = PressAnchorView.find(at: list.convert(point, to: content), in: content), let part = anchor.part
    else { return nil }
    let frame = anchor.convert(anchor.bounds, to: cell)
    switch part {
    case .picture(let picture): return menu(of: picture, in: frame)
    case .person(let person):
      guard let writer else { return nil }
      // Read while the finger still rests: the card has its size when it opens.
      let reading = writer.glance(at: person.key, isMasked: person.profile?.isMasked == true).begin()
      return UIContextMenuConfiguration(
        identifier: PressedCard(frame: frame, radius: AppPreferences.shared.avatars.corner(of: frame.height)) {
          [weak self] in
          self?.openAuthor.handler(person.key)
        },
        previewProvider: { [cardLook] in cardLook.preview(PersonCard(person: person, reading: reading)) },
        actionProvider: { [weak self] _ in
          PostMenuItem.menu(PersonMenu.card(of: person, writer: writer) { self?.openAuthor.handler($0) })
        })
    case .link(let url):
      guard let writer, let page = TextLink.page(at: url) else { return nil }
      let groups = PostMenuItem.linkCard(page, label: url, writer: writer)
      return UIContextMenuConfiguration(
        identifier: PressedCard(frame: frame, radius: 8) { WebLinks.open(page) },
        actionProvider: { _ in PostMenuItem.menu(groups) })
    }
  }

  /// A tap on the lifted picture does what one on its box does.
  private func menu(of picture: PressedPicture, in frame: CGRect) -> UIContextMenuConfiguration {
    let card = PressedCard(frame: frame, radius: HomeMediaView.cornerRadius) { [weak self] in
      guard picture.waiting.isEmpty else {
        for job in picture.waiting { self?.source.perform(.load(job)) }
        return
      }
      self?.pictureTapped(picture.item.knowing(picture.post))
    }
    return UIContextMenuConfiguration(
      identifier: card, actionProvider: { _ in PostMenuItem.menu(PostMenuItem.picture(picture.address)) })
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
    // A button that lifts without names opens nothing, and above all does not do what a tap on it does.
    let open = glance.map { reading in
      { @MainActor [writer] in
        guard let first = reading.value?.lines.first else { return }
        // The reposts come first when there are any.
        writer?.openList?(place == .react ? .reactions : first.sign == .quote ? .quotes : .reposts, post)
      }
    }
    return UIContextMenuConfiguration(
      identifier: PressedCard(frame: frame, open: open), previewProvider: card,
      actionProvider: { _ in PostMenuItem.menu(groups) })
  }

  private var cardLook: PressCardLook {
    PressCardLook(
      route: pictureRoute, dynamicTypeSize: dynamicTypeSize, style: traitCollection.userInterfaceStyle,
      accent: traitCollection.accent)
  }

  func collectionView(
    _ collectionView: UICollectionView,
    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
    animator: any UIContextMenuInteractionCommitAnimating
  ) {
    PressedCard.open(configuration, animator)
  }
}

/// What a long press lifted off the list, and what a tap on it opens.
final class PressedCard: NSObject, NSCopying {
  /// Where in its cell it is; nil: the whole row.
  let frame: CGRect?
  /// Of its corners.
  let radius: CGFloat
  /// Nil: a tap only closes the menu. It opens something and never writes: a tap on a lifted heart is no reaction.
  let open: (@MainActor () -> Void)?

  init(frame: CGRect? = nil, radius: CGFloat? = nil, open: (@MainActor () -> Void)? = nil) {
    (self.frame, self.radius, self.open) = (frame, radius ?? (frame?.height ?? 0) / 2, open)
  }

  func copy(with zone: NSZone? = nil) -> Any { self }

  /// A tap on the card. It goes back to its place first, and only then something opens: the lifted row is the cell itself,
  /// and a page pushed over the list takes that out of its window, which UIKit's previews do not survive.
  @MainActor
  static func open(_ menu: UIContextMenuConfiguration, _ animator: any UIContextMenuInteractionCommitAnimating) {
    animator.preferredCommitStyle = .dismiss
    if let open = (menu.identifier as? PressedCard)?.open { animator.addCompletion { open() } }
  }
}
