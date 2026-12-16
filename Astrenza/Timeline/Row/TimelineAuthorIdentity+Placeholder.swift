import SwiftUI
import TimelineSources

extension TimelineAuthorIdentity {
  /// The placeholder colour of the author's avatar (no image is loaded before the resolvers, M2b-R).
  var placeholderColor: Color {
    switch self {
    case .synthetic(let seed): TimelineAvatarPlaceholder.color(seed: seed)
    case .publicKey(let key): TimelineAvatarPlaceholder.color(seed: Int(key.hex.prefix(4), radix: 16) ?? 0)
    }
  }
}
