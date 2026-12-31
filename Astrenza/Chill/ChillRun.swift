import Foundation
import Observation
import UIKit

/// A scene while it fills the screen (docs/spec.md, "Chill mode"): asks the painter for ten pictures a second, says what
/// lies over them, and keeps the screen on. Nothing of it goes on but while `run` does.
@MainActor @Observable
final class ChillRun {
  let kind: ChillKind
  private(set) var picture: CGImage?
  private(set) var over = Over()
  /// It gave way to what is under it.
  private(set) var isOver = false

  /// Where the band goes on this screen.
  @ObservationIgnored var bandPlace: (ChillKind.Band) -> ChillBand? = { _ in nil }
  @ObservationIgnored private var talk = ChillTalk()
  /// What goes with the picture that is being painted.
  @ObservationIgnored private var next = Over()
  @ObservationIgnored private var isEnding = false
  /// Pictures follow each other, so that it can go as it came.
  @ObservationIgnored private var isMoving = false
  @ObservationIgnored private var runs = 0
  @ObservationIgnored private let painter: ChillPainter
  @ObservationIgnored private let posts: ChillPosts
  @ObservationIgnored private let farSide: FarSide
  @ObservationIgnored private let awake: ScreenAwake

  /// What lies over a picture: it changes together with it, and only when it is another.
  struct Over: Equatable {
    /// What stands on the band, and where the band is.
    var words: ChillTalk.Words?
    var band: ChillBand?
    /// As in `ChillLook`.
    var dark = 0.0
    var open = 0.0
  }

  /// Seconds.
  enum Times {
    static let frame = 0.1
    /// Until it grows dimmer, and how long it takes for that.
    static let bright = 600.0
    static let dims = 10.0
    /// How long the line about its end stands in a still picture.
    static let howToEnd = 5.0
  }

  /// Frames for its coming and going.
  private static let blocks = 5.0

  init(_ kind: ChillKind, posts: ChillPosts, farSide: FarSide, awake: ScreenAwake = ScreenAwake()) {
    (self.kind, self.posts, self.farSide, self.awake) = (kind, posts, farSide, awake)
    painter = ChillPainter(kind, often: farSide.often)
  }

  var tellsTime: Bool { farSide.chill.hasClock }

  /// A tap: it goes as it came.
  func end() {
    isEnding = true
    if !isMoving { isOver = true }
  }

  /// Goes on until the task is cancelled, as when the app leaves the front, or the scene is over. However it ends, the
  /// screen may go dark again.
  func run(isStill: Bool) async {
    let began = ContinuousClock.now
    var due = began
    runs += 1
    let own = runs
    awake.begin()
    isMoving = !isStill
    defer {
      // The next one may go on already.
      if own == runs {
        awake.end()
        isMoving = false
      }
    }
    var turns = 0
    while !Task.isCancelled, !isOver {
      awake.look()
      let seconds = (ContinuousClock.now - began) / .seconds(1)
      if isStill { turn(seconds, isFirst: turns == 0) } else { step(seconds) }
      turns += 1
      guard !isOver else { return }
      let painted = await painter.paint(look(isStill: isStill))
      guard !Task.isCancelled else { return }
      // Without memory for a picture there is nothing to see.
      guard let painted else {
        isOver = true
        return
      }
      show(painted)
      if isStill {
        try? await Task.sleep(for: .seconds(Self.rest(at: Date(), after: seconds, isFirst: over.words == .howToEnd)))
      } else {
        // After a wait it does not hurry.
        due = max(due + .seconds(Times.frame), .now)
        try? await Task.sleep(until: due, tolerance: .seconds(Times.frame / 5))
      }
    }
  }

  private func step(_ seconds: Double) {
    next.open = min(max(next.open + (isEnding ? -1 : 1) / Self.blocks, 0), 1)
    if isEnding, next.open <= 0.01 { isOver = true }
    next.dark = Self.dark(after: seconds, isStill: false)
    // The first picture comes alone.
    if picture != nil { talk.step(nextPost) }
    place(talk.left)
  }

  /// In a still picture a post stands until the next minute.
  private func turn(_ seconds: Double, isFirst: Bool) {
    next.open = 1
    next.dark = Self.dark(after: seconds, isStill: true)
    if !isFirst || talk.words != .howToEnd { talk.turn(to: nextPost()) }
    place(ChillBand.side)
  }

  private func nextPost() -> ChillPost? { farSide.chill.hasPosts ? posts.next() : nil }

  private func place(_ left: Int) {
    var band = talk.words == nil ? nil : bandPlace(kind.band)
    band?.left = left
    if case .post(let post) = talk.words { band?.writer = post.writer }
    (next.words, next.band) = (talk.words, band)
  }

  private func look(isStill: Bool) -> ChillLook {
    ChillLook(
      isStill: isStill, time: tellsTime ? Self.time(Date()) : nil, band: next.band, dark: next.dark, open: next.open)
  }

  private func show(_ picture: ChillPicture) {
    self.picture = picture.image
    if over != next { over = next }
    if let found = picture.found { farSide.saw(found) }
  }

  // MARK: - Times

  /// 0 to 1.
  static func dark(after seconds: Double, isStill: Bool) -> Double {
    let dark = ((seconds - Times.bright) / Times.dims).unit
    return isStill ? dark.rounded(.up) : dark
  }

  /// How long a still picture stands: until the minute is over, or it grows dimmer. `isFirst`: with the line that says
  /// how to end it.
  static func rest(at date: Date, after seconds: Double, isFirst: Bool) -> Double {
    let minute = 60 - date.timeIntervalSince1970.wrapped(60)
    let bright = Times.bright - seconds
    return max(min(isFirst ? Times.howToEnd : minute, minute, bright > 0 ? bright : minute), 0) + 0.05
  }

  /// As this iPhone tells the time: 21:01, or 9:01.
  static func time(_ date: Date, in calendar: Calendar = .current, _ locale: Locale = .current) -> String {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let (hour, minute) = (parts.hour ?? 0, parts.minute ?? 0)
    switch locale.hourCycle {
    case .oneToTwelve, .zeroToEleven: return "\((hour + 11) % 12 + 1):\(minute < 10 ? "0" : "")\(minute)"
    default: return "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }
  }
}
