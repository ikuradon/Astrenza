import SwiftUI

/// The outline of every avatar, one of three to choose (docs/spec.md, "Display").
public enum AvatarForm: String, CaseIterable, Sendable {
  case round
  case rounded
  case square

  /// The corners of an avatar with this side.
  public func corner(of side: CGFloat) -> CGFloat {
    switch self {
    case .round: side / 2
    case .rounded: side / 5
    // Less on the smallest ones, which would be rounder than `rounded` is.
    case .square: min(Corner.small, side / 10)
    }
  }
}

/// An avatar's outline: what it is cut to, where it takes taps, and the ring round it. The size is the same in every form.
public struct AvatarShape: Shape {
  let form: AvatarForm
  /// How far it goes beyond the avatar on each side, whose corners it follows.
  let ring: CGFloat

  public init(_ form: AvatarForm, ring: CGFloat = 0) { (self.form, self.ring) = (form, ring) }

  public func path(in rect: CGRect) -> Path {
    if form == .round { return Circle().path(in: rect) }
    let side = min(rect.width, rect.height) - 2 * ring
    return Path(roundedRect: rect, cornerRadius: form.corner(of: max(side, 0)) + ring)
  }
}
