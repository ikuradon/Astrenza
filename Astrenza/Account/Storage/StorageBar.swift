import SwiftUI
import UIKit

/// How the parts share the room, from the one end to the other. The rows below it name each part with its size, so
/// VoiceOver leaves the bar out.
struct StorageBar: View {
  let parts: [(part: StoragePart, bytes: Int64)]
  @ScaledMetric private var height: CGFloat = 18

  private static let space: CGFloat = 2
  /// Of the smallest part: it is there.
  private static let least: CGFloat = 3

  var body: some View {
    GeometryReader { proxy in
      HStack(spacing: Self.space) {
        ForEach(widths(in: proxy.size.width), id: \.part) { part, width in
          Rectangle().fill(part.color).frame(width: width)
        }
      }
    }
    .frame(height: height)
    .background(Color(uiColor: .tertiarySystemFill))
    .clipShape(.rect(cornerRadius: 4))
    .accessibilityHidden(true)
  }

  private func widths(in width: CGFloat) -> [(part: StoragePart, width: CGFloat)] {
    let shown = parts.filter { $0.bytes > 0 }
    let total = Double(shown.reduce(0) { $0 + $1.bytes })
    let count = CGFloat(shown.count)
    let room = max(0, width - Self.space * max(0, count - 1) - Self.least * count)
    return shown.map { ($0.part, Self.least + room * CGFloat(Double($0.bytes) / total)) }
  }
}

extension StoragePart {
  var title: LocalizedStringKey {
    switch self {
    case .posts: "Posts"
    case .profilesAndLists: "Profiles and lists"
    case .pictures: "Pictures"
    case .messages: "Messages"
    case .other: "Other"
    case .unused: "Empty space in the files"
    }
  }

  /// Told apart by people who see few colours, in light and dark; the rows name each part as well.
  var color: Color {
    switch self {
    case .posts: Self.color(light: 0x257DE0, dark: 0x338CED)
    case .profilesAndLists: Self.color(light: 0xF47230, dark: 0xE76624)
    case .pictures: Self.color(light: 0x00B894, dark: 0x00A888)
    case .messages: Self.color(light: 0xF2A600, dark: 0xD28E05)
    case .other: Color(uiColor: .systemGray)
    case .unused: Color(uiColor: .systemGray4)
    }
  }

  private static func color(light: UInt32, dark: UInt32) -> Color {
    func color(_ hex: UInt32) -> UIColor {
      UIColor(
        red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1)
    }
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
  }
}
