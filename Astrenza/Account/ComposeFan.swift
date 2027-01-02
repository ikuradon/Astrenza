import AstrenzaDesign
import Observation
import Store
import SwiftUI

/// Where the fan's round buttons stand: on a quarter of a circle around the button it opens from, from straight up to the
/// free side, away from the hand, which comes from below. Only near the top of the screen does it turn downwards, as far
/// as it must.
struct ComposeArc: Equatable {
  /// The middle of each, from the top on.
  let places: [CGPoint]
  let middle: CGPoint
  private let page: CGRect

  /// What a finger touches, and how much larger the button under it is.
  static let side = Tap.usual.side
  static let growth: CGFloat = 1.25
  /// How far from the middle of a button a finger still means it.
  private static let reach: CGFloat = 36
  /// The height left for a word over the highest of them, and under the lowest.
  private static let wordRoom: CGFloat = 40

  /// `page`: the screen without what its round corners and the bar at its end take.
  init(of count: Int, around middle: CGPoint, in page: CGRect) {
    let steps = CGFloat(max(count - 1, 1))
    let step = min(90 / steps, 36)
    // So far out that there is room between them.
    let radius = max(104, (Self.side + Space.roomy) / 2 / sin(step / 2 * .pi / 180))
    let free: CGFloat = middle.x > page.midX ? -1 : 1
    let room = page.insetBy(dx: Self.side / 2 + Space.usual, dy: Self.side / 2 + Space.usual)
    let high = room.insetBy(dx: 0, dy: Self.wordRoom)
    func places(turned: CGFloat) -> [CGPoint] {
      (0..<count).map { number in
        let angle = (turned + 45 + step * (CGFloat(number) - CGFloat(count - 1) / 2)) * .pi / 180
        return CGPoint(x: middle.x + free * radius * sin(angle), y: middle.y - radius * cos(angle))
      }
    }
    func beyond(_ places: [CGPoint]) -> CGFloat {
      places.map { max(high.minY - $0.y, $0.y - high.maxY, 0) }.max() ?? 0
    }
    let turns = stride(from: CGFloat(0), through: 90, by: 3).map(places)
    let best = turns.first { beyond($0) == 0 } ?? turns.min { beyond($0) < beyond($1) } ?? []
    self.places = best.map { place in
      CGPoint(x: min(max(place.x, room.minX), room.maxX), y: min(max(place.y, room.minY), room.maxY))
    }
    (self.middle, self.page) = (middle, page)
  }

  /// Which of them a finger there means.
  func index(at finger: CGPoint) -> Int? {
    let nearest = places.indices.min { distance(finger, places[$0]) < distance(finger, places[$1]) }
    return nearest.flatMap { distance(finger, places[$0]) <= Self.reach ? $0 : nil }
  }

  /// Where the middle of its word is: farther out than the button, so that it lies over none and no finger over it.
  func word(at index: Int, size: CGSize) -> CGPoint {
    let place = places[index]
    let far = max(distance(place, middle), 1)
    let (x, y) = ((place.x - middle.x) / far, (place.y - middle.y) / far)
    let out = Self.side / 2 * Self.growth + Space.usual + abs(x) * size.width / 2 + abs(y) * size.height / 2
    let room = page.insetBy(dx: size.width / 2 + Space.usual, dy: size.height / 2)
    return CGPoint(
      x: max(min(place.x + x * out, room.maxX), room.minX), y: max(min(place.y + y * out, room.maxY), room.minY))
  }

  private func distance(_ one: CGPoint, _ other: CGPoint) -> CGFloat { hypot(one.x - other.x, one.y - other.y) }
}

/// The fan of the button for a new post (docs/spec.md, "The compose button"), one for the account: a finger that leaves
/// the button opens it, or one that comes in over the edge of a list (`TimelineSwipe`), and has it until it is lifted.
/// Places are those of the screen.
@MainActor @Observable
final class ComposeFan {
  struct Opened: Equatable {
    let arc: ComposeArc
    let ways: [ComposeWay]
    /// It came out of the button, which stays bright.
    let isOfButton: Bool
  }

  private(set) var opened: Opened?
  /// Under the finger.
  private(set) var chosen: Int? { didSet { if chosen != nil, chosen != oldValue { ticks += 1 } } }
  private(set) var ticks = 0
  /// The draft written last, once the drafts were read.
  var lastDraft: DraftPlace?
  /// The list of the drafts is open.
  var isShowingDrafts = false
  /// Where it may stand (`ComposeFanView`).
  @ObservationIgnored var page = CGRect.zero

  /// Nothing happens without ways. `middle`: that of the button.
  func open(_ ways: [ComposeWay], around middle: CGPoint, isOfButton: Bool = true) {
    guard !ways.isEmpty else { return }
    chosen = nil
    opened = Opened(
      arc: ComposeArc(of: ways.count, around: middle, in: page), ways: ways, isOfButton: isOfButton)
  }

  /// At the height of a finger that came in over the right edge, as far from that as the button would be.
  func open(_ ways: [ComposeWay], atRightEdgeBeside finger: CGPoint) {
    let middle = CGPoint(x: page.maxX - Space.overlay.trailing - ComposeButton.size / 2, y: finger.y)
    open(ways, around: middle, isOfButton: false)
  }

  func moved(to finger: CGPoint) {
    let new = opened?.arc.index(at: finger)
    if new != chosen { chosen = new }
  }

  /// The finger was lifted: what it was on.
  func letGo() -> ComposeWay? {
    defer { close() }
    guard let opened, let chosen else { return nil }
    return opened.ways[chosen]
  }

  func close() { (opened, chosen) = (nil, nil) }
}

/// Draws it over the whole screen. The finger is the button's or the list's, so nothing here takes a touch, and VoiceOver
/// has the same ways as actions of the button.
struct ComposeFanView: View {
  let fan: ComposeFan

  var body: some View {
    GeometryReader { page in
      let frame = page.frame(in: .global)
      ZStack {
        if let opened = fan.opened {
          // What is behind it steps back.
          Color.black.opacity(0.35).ignoresSafeArea()
          ZStack { buttons(opened) }.offset(x: -frame.minX, y: -frame.minY)
        }
      }
      .onChange(of: frame, initial: true) { fan.page = frame }
    }
    .ignoresSafeArea(.keyboard)
    .animation(Motion.fade.animation, value: fan.opened == nil)
    .tapFeedback(fan.ticks, ofButton: false)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  @ViewBuilder private func buttons(_ opened: ComposeFan.Opened) -> some View {
    if opened.isOfButton {
      Button(action: {}, label: { ComposeSign() }).buttonStyle(.main(.floating)).position(opened.arc.middle)
    }
    ForEach(Array(opened.ways.enumerated()), id: \.element) { number, way in
      FanButton(
        way: way, place: opened.arc.places[number], middle: opened.arc.middle, isChosen: fan.chosen == number)
    }
    if let chosen = fan.chosen {
      FanWordPlace(arc: opened.arc, index: chosen) {
        FloatingPill { Text(opened.ways[chosen].title).lineLimit(1) }.grows(to: .control)
      }
    }
  }
}

/// One of the round buttons. It flies out of the middle, and with Reduce Motion it is at its place at once.
private struct FanButton: View {
  let way: ComposeWay
  let place: CGPoint
  let middle: CGPoint
  let isChosen: Bool
  @State private var isOut = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let flies = !isOut && !reduceMotion
    Button(action: {}, label: { Image(systemName: way.symbol) })
      .buttonStyle(isChosen ? .main(.round) : .quiet(.round))
      .background(Color(.systemBackground), in: .circle)
      .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
      .scaleEffect(flies ? 0.4 : isChosen ? ComposeArc.growth : 1)
      .animation(Motion.answer.animation, value: isChosen)
      .opacity(isOut ? 1 : 0)
      .position(flies ? middle : place)
      .onAppear { withAnimation((reduceMotion ? Motion.fade : .move).animation) { isOut = true } }
  }
}

private struct FanWordPlace: Layout {
  let arc: ComposeArc
  let index: Int

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    guard let word = subviews.first else { return }
    let size = word.sizeThatFits(.unspecified)
    let middle = arc.word(at: index, size: size)
    word.place(
      at: CGPoint(x: bounds.minX + middle.x, y: bounds.minY + middle.y), anchor: .center, proposal: .unspecified)
  }
}
