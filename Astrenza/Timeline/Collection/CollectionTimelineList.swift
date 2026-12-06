import SwiftUI

/// `UICollectionView` implementation (compositional layout, diffable data source, `contentOffset`
/// compensation, cells via `UIHostingConfiguration` showing `TimelineRowView`). Not built yet.
struct CollectionTimelineList: View {
  let store: TimelineStore

  var body: some View {
    TimelineNotImplementedView(name: "UICollectionView")
  }
}
