import NostrKit
import SwiftUI
import TimelineSources

extension TimelineAuthorIdentity {
  /// The colour of the author's avatar while no picture is loaded: the same one for a key, wherever it shows.
  var placeholderColor: Color {
    switch self {
    case .synthetic(let seed): TimelineAvatarPlaceholder.color(seed: seed)
    case .publicKey(let key): TimelineAvatarPlaceholder.color(key: key)
    }
  }
}

/// An avatar without a picture: a colour per author.
enum TimelineAvatarPlaceholder {
  /// From every byte of the key (FNV-1a), so keys that begin alike still differ.
  static func color(key: PublicKey) -> Color {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in key.bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
    return Color(
      hue: Double(hash % 360) / 360, saturation: 0.45 + Double((hash >> 16) % 3) * 0.1,
      brightness: 0.7 + Double((hash >> 32) % 3) * 0.06)
  }

  /// The synthetic source's.
  static func color(seed: Int) -> Color {
    Color(hue: Double(seed % 36) / 36, saturation: 0.5, brightness: 0.8)
  }
}
