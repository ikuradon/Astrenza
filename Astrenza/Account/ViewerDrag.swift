import CoreGraphics

/// What a finger's drag over the full-screen viewer does, and the numbers it goes by (docs/spec.md, "A post in a list").
/// It is decided once, from the drag's first points, and stays until the finger is lifted: a drag to the next picture
/// never closes the viewer, however far down it wanders, and one that closes it never turns a page.
enum ViewerDrag: Equatable {
  /// Up or down: the picture goes with the finger.
  case close
  /// Sideways on a video alone in its post: its time.
  case time

  /// `nil`: the drag belongs to the pages, or moves an enlarged picture.
  init?(towards move: CGPoint, isEnlarged: Bool, hasPages: Bool, hasTime: Bool) {
    if isEnlarged { return nil }
    if abs(move.y) > abs(move.x) {
      self = .close
    } else if hasTime, !hasPages {
      self = .time
    } else {
      return nil
    }
  }

  /// Lifted after `move` points up or down, at `speed` points a second, the finger closes the viewer: far enough, or
  /// thrown. Not when it was on its way back.
  static func closes(after move: CGFloat, speed: CGFloat, height: CGFloat) -> Bool {
    if move * speed < 0, abs(speed) > 100 { return false }
    return abs(move + speed * 0.1) > max(100, height * 0.18) || abs(move) > 30 && abs(speed) > 900
  }

  /// How large the picture is meanwhile: a little smaller the further it is from its place.
  static func scale(after move: CGFloat, height: CGFloat) -> CGFloat {
    guard height > 0 else { return 1 }
    return 1 - 0.25 * min(1, abs(move) / (height * 0.6))
  }

  /// How much of the black behind it is left.
  static func darkness(after move: CGFloat, height: CGFloat) -> CGFloat {
    guard height > 0 else { return 1 }
    return max(0, 1 - abs(move) / (height * 0.3))
  }

  /// How far a drag of `move` points moves the time: a short video's whole length across the screen, a minute and a half
  /// of a long one. The bar goes further.
  static func seconds(for move: CGFloat, width: CGFloat, length: Double) -> Double {
    guard width > 0 else { return 0 }
    return Double(move / width) * min(length, 90)
  }
}
