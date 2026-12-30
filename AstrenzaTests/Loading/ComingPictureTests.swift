import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// The planet in the box of a picture on its way (docs/spec.md, "While something loads").
@MainActor
@Suite(.serialized)
struct ComingPictureTests {
  /// What is there within a moment shows no planet.
  @Test func thePlanetShowsOnlyWhatTakesAMoment() async throws {
    let window = try HomeLatePictureTests.window(showing: UIHostingController(rootView: Self.box(height: 100)))
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    let planet = try #require(Self.planets(in: window).first)
    CATransaction.flush()
    #expect(planet.layer.presentation()?.opacity == 0)
    try await Task.sleep(for: .seconds(1))
    #expect(planet.layer.presentation()?.opacity == 1)
  }

  /// A list keeps cells of rows that scrolled away, hidden, for the next ones: nothing turns in them.
  @Test func thePlanetOfARowThatScrolledAwayStops() async throws {
    let rows = Rows()
    let window = try HomeLatePictureTests.window(showing: rows)
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    #expect(!Self.planets(in: window).isEmpty)
    for row in [12, 24, 36] {
      rows.collectionView.scrollToItem(at: IndexPath(item: row, section: 0), at: .top, animated: false)
      window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(50))
    }
    let seen = rows.collectionView.visibleCells.flatMap(Self.planets)
    let gone = rows.gone.flatMap(Self.planets)
    #expect(!seen.isEmpty && !gone.isEmpty)
    let stopped = (seen: seen.count { $0.isHidden }, gone: gone.count { $0.isHidden })
    #expect(stopped == (seen: 0, gone: gone.count))
  }

  static func box(height: CGFloat) -> some View {
    ComingPicture(
      url: "https://media.example.com/a.jpg", use: .media, isThere: false, isComing: true, isOnPicture: false
    ) {
      Color.green
    } standIn: {
      Color.gray
    }
    .frame(height: height)
  }

  private static func planets(in view: UIView) -> [LoadingPlanetView] {
    view.subviews.flatMap { ($0 as? LoadingPlanetView).map { [$0] } ?? planets(in: $0) }
  }

  private final class Rows: UICollectionViewController {
    /// The cells that were on the screen and are not any more.
    private(set) var gone: Set<UICollectionViewCell> = []

    init() {
      super.init(collectionViewLayout: UICollectionViewCompositionalLayout.list(using: .init(appearance: .plain)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "row")
    }

    override func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { 50 }

    override func collectionView(
      _ view: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
      let cell = view.dequeueReusableCell(withReuseIdentifier: "row", for: indexPath)
      cell.contentConfiguration = UIHostingConfiguration {
        // The low rows need more cells than the high ones after them.
        ComingPictureTests.box(height: indexPath.item < 10 ? 40 : 240)
      }
      return cell
    }

    override func collectionView(
      _ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) { gone.remove(cell) }

    override func collectionView(
      _ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) { gone.insert(cell) }
  }
}
