import HomeTimeline
import UIKit
import UniformTypeIdentifiers

/// A post that is dragged into another app (docs/spec.md, "Long press"): its text with its address, or the address alone
/// where no text is taken.
@MainActor
enum DraggedPost {
  /// Nothing of it is read before the other app asks. Empty where there is no post.
  static func provider(of post: HomePost?, by writer: AccountWriter?) -> NSItemProvider {
    let provider = NSItemProvider()
    guard let post, let writer else { return provider }
    // What the list covers or folds nobody saw yet.
    let hasText = !post.isCovered && !post.mute.isOneLine
    offer(.utf8PlainText, by: provider) {
      let text = hasText ? await writer.text(about: post.id) : nil
      return [text, await writer.address(of: post)].compactMap { $0?.isEmpty == false ? $0 : nil }
        .joined(separator: "\n\n")
    }
    offer(.url, by: provider) { await writer.address(of: post) }
    return provider
  }

  private static func offer(
    _ type: UTType, by provider: NSItemProvider, _ read: @escaping @MainActor @Sendable () async -> String
  ) {
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
      let read = Task { done(Data(await read().utf8), nil) }
      let progress = Progress(totalUnitCount: 1)
      progress.cancellationHandler = { read.cancel() }
      return progress
    }
  }
}

/// From a row of a timeline, beside the long press: whoever goes on holding and moves the finger takes the post along.
extension CollectionTimelineController: UICollectionViewDragDelegate {
  func collectionView(
    _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath
  ) -> [UIDragItem] {
    guard ids.indices.contains(indexPath.item), let menu = menu(of: ids[indexPath.item]) else { return [] }
    return [UIDragItem(itemProvider: DraggedPost.provider(of: menu.post, by: menu.writer))]
  }

  func collectionView(
    _ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath
  ) -> UIDragPreviewParameters? {
    let parameters = UIDragPreviewParameters()
    parameters.backgroundColor = .systemBackground
    return parameters
  }
}
