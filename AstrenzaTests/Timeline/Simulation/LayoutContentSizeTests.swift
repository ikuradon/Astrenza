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

  /// Forty rows of 100 pt laid out, then a structural batch that leaves ten (UIKit holds the new 1,000 pt while
  /// `contentSize` still reads 4,000 pt until its next layout pass), the offset at 50 pt and the first row shrunk by
  /// 10 pt, compensated: the offset must be 40 pt and the content 990 pt. The mutated layout (the difference taken from
  /// `contentSize`) counts the batch's 3,000 pt twice and clamps the offset to the top.
  @Test(arguments: [false, true])
  func aHeightChangeRightAfterAStructuralBatchKeepsTheOffset(mutated: Bool) throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    let layout = TimelineStackLayout()
    layout.reportsAgainstHeldHeight = !mutated
    let collectionView = UICollectionView(frame: window.bounds, collectionViewLayout: layout)
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "row")
    let rows = Rows()
    collectionView.dataSource = rows
    window.addSubview(collectionView)
    window.isHidden = false
    defer { window.isHidden = true }
    rows.count = 40
    layout.setHeights(Array(repeating: 100, count: 40))
    collectionView.reloadData()
    collectionView.layoutIfNeeded()
    collectionView.contentOffset.y = 2_000
    collectionView.layoutIfNeeded()
    #expect(collectionView.contentSize.height == 4_000)

    UIView.performWithoutAnimation {
      collectionView.performBatchUpdates {
        rows.count = 10
        layout.setHeights(Array(repeating: 100, count: 10))
        collectionView.deleteItems(at: (10..<40).map { IndexPath(item: $0, section: 0) })
      }
    }
    collectionView.contentOffset.y = 50
    layout.updateHeights([0: 90])
    layout.commitHeightChanges(offsetAdjustment: -10)
    collectionView.layoutIfNeeded()
    if mutated {
      #expect(collectionView.contentOffset.y < 39, "the double-counted change clamps the offset")
    } else {
      #expect(collectionView.contentOffset.y == 40)
      #expect(collectionView.contentSize.height == 990)
    }
  }

  /// Forty rows of 100 pt laid out (UIKit read 4,000 pt of content), the offset 48 pt short of the end, then two rows
  /// above it shrunk by 50 pt each in two compensated commits with no layout pass between them: the offset must be
  /// 100 pt lower and the content 3,900 pt. UIKit holds the first commit's adjustment until its next layout pass, so a
  /// second difference taken from the height it last read counts the first change again, leaves 3,850 pt of content
  /// and clamps the offset into it.
  @Test func aSecondHeightChangeBeforeTheNextLayoutPassKeepsTheOffset() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
    let layout = TimelineStackLayout()
    let collectionView = UICollectionView(frame: window.bounds, collectionViewLayout: layout)
    collectionView.contentInsetAdjustmentBehavior = .never
    collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "row")
    let rows = Rows()
    collectionView.dataSource = rows
    window.addSubview(collectionView)
    window.isHidden = false
    defer { window.isHidden = true }
    rows.count = 40
    layout.setHeights(Array(repeating: 100, count: 40))
    collectionView.reloadData()
    collectionView.layoutIfNeeded()
    let end: CGFloat = 4_000 - 852
    collectionView.contentOffset.y = end - 48
    collectionView.layoutIfNeeded()
    #expect(collectionView.contentSize.height == 4_000)

    layout.updateHeights([0: 50])
    layout.commitHeightChanges(offsetAdjustment: -50)
    #expect(collectionView.contentOffset.y == end - 98)
    #expect(collectionView.contentSize.height == 3_950)
    layout.updateHeights([1: 50])
    layout.commitHeightChanges(offsetAdjustment: -50)
    #expect(collectionView.contentOffset.y == end - 148, "the second commit clamped the offset")
    #expect(collectionView.contentSize.height == 3_900)
    collectionView.layoutIfNeeded()
    #expect(collectionView.contentOffset.y == end - 148)
    #expect(collectionView.contentSize.height == 3_900)
  }
}
