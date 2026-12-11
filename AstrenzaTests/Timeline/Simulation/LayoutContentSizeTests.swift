import Testing
import UIKit

@testable import Astrenza

/// `TimelineStackLayout` and UIKit's content size (decision 0002, "Reading position and unread badge"): a height
/// change committed after a full `setHeights`, before UIKit's next layout pass, must leave an offset past the old end
/// of the content where the compensation puts it. A relaunch restore is placed exactly there: in the first layout pass
/// of the restored list, right after the heights of every row were set.
@MainActor
@Suite(.serialized)
struct LayoutContentSizeTests {
  final class Rows: NSObject, UICollectionViewDataSource {
    var count = 0

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(
      _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
      collectionView.dequeueReusableCell(withReuseIdentifier: "row", for: indexPath)
    }
  }

  /// Three rows laid out (UIKit holds 300 pt of content), then 212 rows of 100 pt set, the offset placed at 18000 pt
  /// and a row above grown by 50 pt, compensated: the offset must be 18050 pt. The mutated layout (the pending
  /// change alone reported) clamps it into the 350 pt UIKit then believes in.
  @Test(arguments: [false, true])
  func aHeightChangeAfterAllHeightsWereSetKeepsAnOffsetPastTheOldEnd(mutated: Bool) throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    let layout = TimelineStackLayout()
    layout.reportsLayoutContentSize = !mutated
    let collectionView = UICollectionView(frame: window.bounds, collectionViewLayout: layout)
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "row")
    let rows = Rows()
    collectionView.dataSource = rows
    window.addSubview(collectionView)
    window.isHidden = false
    defer { window.isHidden = true }
    rows.count = 3
    layout.setHeights([100, 100, 100])
    collectionView.reloadData()
    collectionView.layoutIfNeeded()
    #expect(collectionView.contentSize.height == 300)

    rows.count = 212
    collectionView.reloadData()
    layout.setHeights(Array(repeating: 100, count: 212))
    collectionView.contentOffset.y = 18_000
    layout.updateHeights([10: 150])
    layout.commitHeightChanges(offsetAdjustment: 50)
    if mutated {
      #expect(collectionView.contentOffset.y < 1_000, "the stale content size clamps the offset")
    } else {
      #expect(collectionView.contentOffset.y == 18_050)
      #expect(collectionView.contentSize.height == 21_250)
    }
  }
}
