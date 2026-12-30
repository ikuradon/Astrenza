import HomeTimeline

// MARK: Gap rows with the window
extension HomeTimelineSource {
  /// Where a gap row of `range` shows, and the part of its range a tap loads (decision 0002, "Gaps"), or `nil` when it
  /// overlaps no loaded stretch. It shows in the lowest stretch its range overlaps (a hole that overlaps two stretches
  /// has one row, in the lower one): at its oldest end (or where the list jumps, `gapSecond`) when that lies inside the
  /// stretch, else at the stretch's lower edge; a tap loads only the part inside that stretch.
  func gapPlacement(_ range: ClosedRange<Int64>) -> (key: HomeRowKey, loads: ClosedRange<Int64>)? {
    let natural = HomeGapKeys.key(gapSecond(range.lowerBound))
    let shape = materializer.shape
    // The edge the tail faces: the oldest post shown while older posts stay in the store, else the oldest second the
    // list shows, if any (`HomeEndState.floor`).
    let tailEdge = materializer.closed ? materializer.order.last : shape.tail.appendFloor.map(HomeGapKeys.key)
    var stretches: [(upper: HomeOrder?, lower: HomeOrder?)] = []
    if let below = shape.lower?.upper {
      stretches = [(below, tailEdge), (nil, shape.top.lower)]
    } else {
      stretches = [(nil, tailEdge)]
    }
    for (upper, lower) in stretches {
      let top = upper?.createdAt ?? .max
      let bottom = lower?.createdAt ?? .min
      guard range.upperBound >= bottom, range.lowerBound <= top else { continue }
      let loads = max(range.lowerBound, bottom)...min(range.upperBound, top)
      if let lower, lower < natural {
        return (HomeRowKey(lower, rank: .gap, lowerBound: range.lowerBound), loads)
      }
      return (HomeRowKey(natural, rank: .gap, lowerBound: range.lowerBound), loads)
    }
    return nil
  }

  /// Where a gap row sorts now (`gapPlacement`); `nil` when it overlaps no loaded stretch.
  func gapKey(_ gap: HomeGap) -> HomeRowKey? {
    gapPlacement(gap.range)?.key
  }
}
