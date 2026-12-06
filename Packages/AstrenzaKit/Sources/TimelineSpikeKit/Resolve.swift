/// A piece of a row that resolves after the row is first shown. Every case is policy-compliant:
/// the 4.5(a) layout reserves its space up front, so resolving it must not change the row height.
public enum ResolvablePart: String, CaseIterable, Hashable, Sendable {
  /// Author kind 0: display name and avatar on the fixed name line.
  case authorProfile
  /// NIP-05 verification badge in its fixed slot.
  case nip05
  /// The reply parent's author name on the fixed reply-context line.
  case replyParentProfile
  /// Custom emoji images inside their fixed line-height boxes.
  case customEmoji
  /// Inline mention display names, truncated to the short npub width.
  case mentionProfiles
  /// Image or video content inside its pre-sized box.
  case media
  /// Link preview title and image inside the fixed-height card.
  case linkPreview
  /// Quoted or referenced note content, clamped to the fixed card (or "muted quote").
  case quote
  /// Repost target content, clamped to the fixed placeholder card.
  case repostTarget
}

/// What a resolve does to a row.
public enum ResolveEffect: Hashable, Sendable {
  /// A policy-compliant resolve. Must not change row height.
  case part(ResolvablePart)
  /// New reaction / repost / zap counts. Text only; must not change row height.
  case counts(ActionCounts)
  /// Deliberately unclamped growth that the layout policy cannot absorb (a "missed case"). Grows the
  /// row by exactly `points` at its bottom edge, to exercise anchoring.
  case unclampedGrowth(points: Double)

  /// Height change this effect must produce: 0 for policy-compliant resolves.
  public var expectedHeightDelta: Double {
    if case .unclampedGrowth(let points) = self { return points }
    return 0
  }

  public var isGrowth: Bool { expectedHeightDelta != 0 }
}

/// One scheduled resolve for a row. `delay` is measured from the row's activation (insertion or
/// first appearance), already multiplied by the scenario's `timeScale`.
public struct ScheduledResolve: Hashable, Sendable {
  public let rowID: TimelineRowID
  public let delay: Double
  public let effect: ResolveEffect

  public init(rowID: TimelineRowID, delay: Double, effect: ResolveEffect) {
    self.rowID = rowID
    self.delay = delay
    self.effect = effect
  }
}

/// Mutable presentation state of a row on top of its immutable event.
public struct RowResolveState: Hashable, Sendable {
  public var resolvedParts: Set<ResolvablePart>
  public var counts: ActionCounts
  /// Sum of unclamped growth applied so far, in points.
  public var extraHeight: Double
  /// The user expanded "show more" on the text body (user-started growth).
  public var isExpanded: Bool
  /// The user revealed a content-warning cover (user-started growth).
  public var isContentRevealed: Bool
  /// The user muted this row's author while it was visible: dimmed in place, same height.
  public var isDimmedByMute: Bool

  public init(
    resolvedParts: Set<ResolvablePart> = [], counts: ActionCounts = .zero, extraHeight: Double = 0,
    isExpanded: Bool = false, isContentRevealed: Bool = false, isDimmedByMute: Bool = false
  ) {
    self.resolvedParts = resolvedParts
    self.counts = counts
    self.extraHeight = extraHeight
    self.isExpanded = isExpanded
    self.isContentRevealed = isContentRevealed
    self.isDimmedByMute = isDimmedByMute
  }

  public func isResolved(_ part: ResolvablePart) -> Bool {
    resolvedParts.contains(part)
  }

  public mutating func apply(_ effect: ResolveEffect) {
    switch effect {
    case .part(let part): resolvedParts.insert(part)
    case .counts(let counts): self.counts = counts
    case .unclampedGrowth(let points): extraHeight += points
    }
  }
}

/// An event plus its presentation state: what a list renders.
public struct SyntheticRow: Hashable, Sendable, Identifiable {
  public let event: SyntheticEvent
  public var state: RowResolveState

  public init(event: SyntheticEvent, state: RowResolveState = RowResolveState()) {
    self.event = event
    self.state = state
  }

  public var id: TimelineRowID { event.id }
}

/// Builds the resolve schedule of an event.
public enum ResolveScheduleBuilder {
  /// Maximum resolve delay before `timeScale` (plan 4.5 d: 0-3 s).
  public static let maximumDelay = 3.0
  /// Range of deliberately unclamped growth, in points.
  public static let growthRange = 20...300
  /// Probability that an event gets one unclamped growth resolve.
  public static let growthProbability = 0.2

  /// The parts of `event` that resolve late.
  public static func resolvableParts(of event: SyntheticEvent) -> [ResolvablePart] {
    switch event.kind {
    case .gap:
      return []
    case .repost:
      var parts: [ResolvablePart] = [.authorProfile, .repostTarget]
      if event.author.hasNIP05 { parts.append(.nip05) }
      return parts
    case .note:
      let candidates: [(ResolvablePart, Bool)] = [
        (.authorProfile, true),
        (.nip05, event.author.hasNIP05),
        (.replyParentProfile, event.replyTo != nil),
        (.customEmoji, event.body.hasCustomEmoji),
        (.mentionProfiles, !event.body.mentions.isEmpty),
        (.media, event.media != nil),
        (.linkPreview, event.linkPreview != nil),
        (.quote, event.quote != nil),
      ]
      return candidates.filter(\.1).map(\.0)
    }
  }

  /// Policy-compliant resolves for every late part, one or two count updates, and with
  /// `growthProbability` one unclamped growth. Delays are in `0...maximumDelay * timeScale`.
  public static func schedule(
    for event: SyntheticEvent, timeScale: Double, includeGrowth: Bool = true,
    using generator: inout SeededGenerator
  ) -> [ScheduledResolve] {
    if case .gap = event.kind { return [] }
    let maxDelay = maximumDelay * timeScale
    var resolves = resolvableParts(of: event).map {
      ScheduledResolve(rowID: event.id, delay: generator.double(in: 0...maxDelay), effect: .part($0))
    }
    let countUpdates = generator.int(in: 1...2)
    for index in 0..<countUpdates {
      let counts = index == countUpdates - 1 ? event.finalCounts : partialCounts(event.finalCounts)
      resolves.append(
        ScheduledResolve(rowID: event.id, delay: generator.double(in: 0...maxDelay), effect: .counts(counts)))
    }
    if includeGrowth && generator.chance(growthProbability) {
      let points = Double(generator.int(in: growthRange))
      resolves.append(
        ScheduledResolve(
          rowID: event.id, delay: generator.double(in: 0...maxDelay), effect: .unclampedGrowth(points: points)))
    }
    return resolves.sorted { $0.delay < $1.delay }
  }

  private static func partialCounts(_ counts: ActionCounts) -> ActionCounts {
    ActionCounts(
      replies: counts.replies / 2, reposts: counts.reposts / 2, reactions: counts.reactions / 2,
      zapSats: counts.zapSats / 2)
  }
}
