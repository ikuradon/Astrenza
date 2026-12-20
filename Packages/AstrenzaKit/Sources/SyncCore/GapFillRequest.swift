/// Which end of a gap a fill loads (decision 0002, "Gap load").
public enum GapEnd: Hashable, Sendable {
  /// The whole range, its missing pieces newest first.
  case newer
  /// A slice from the range's oldest end, `span` seconds long (clamped to `GapFillRequest.spans`), its missing pieces
  /// oldest first: the budget is spent next to the posts below the gap first.
  case older(span: Int64)
}

/// A gap fill: the range the timeline asks for (a gap row's, clipped to what it shows) and the end it loads.
public struct GapFillRequest: Hashable, Sendable {
  public var range: ClosedRange<Int64>
  public var end: GapEnd

  /// The spans an older-end slice may have: an hour to a day.
  public static let spans: ClosedRange<Int64> = 3600...86_400

  public init(_ range: ClosedRange<Int64>, end: GapEnd = .newer) {
    self.range = range
    self.end = end
  }

  /// What the fill asks for at `unixNow`: the range up to now, or for the older end its slice from the oldest end;
  /// nil when the range starts after now.
  public func asked(unixNow: Int64) -> ClosedRange<Int64>? {
    guard range.lowerBound <= unixNow else { return nil }
    let upper = min(range.upperBound, unixNow)
    switch end {
    case .newer: return range.lowerBound...upper
    case .older(let span):
      let span = min(max(span, Self.spans.lowerBound), Self.spans.upperBound)
      let (top, overflow) = range.lowerBound.addingReportingOverflow(span)
      return range.lowerBound...(overflow ? upper : min(upper, top))
    }
  }
}
