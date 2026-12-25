import SwiftUI
import UIKit

/// How parts share a whole, from the one end to the other ("Storage", "Data use"). The rows below it name each part with
/// its size, so VoiceOver leaves the bar out.
struct PartsBar: View {
  let parts: [(color: Color, bytes: Int64)]
  @ScaledMetric private var height: CGFloat = 18

  private static let space: CGFloat = 2
  /// Of the smallest part: it is there.
  private static let least: CGFloat = 3

  var body: some View {
    GeometryReader { proxy in
      HStack(spacing: Self.space) {
        ForEach(Array(widths(in: proxy.size.width).enumerated()), id: \.offset) { _, part in
          Rectangle().fill(part.color).frame(width: part.width)
        }
      }
    }
    .frame(height: height)
    .background(Color(uiColor: .tertiarySystemFill))
    .clipShape(.rect(cornerRadius: 4))
    .accessibilityHidden(true)
  }

  private func widths(in width: CGFloat) -> [(color: Color, width: CGFloat)] {
    let shown = parts.filter { $0.bytes > 0 }
    let total = Double(shown.reduce(0) { $0 + $1.bytes })
    let count = CGFloat(shown.count)
    let room = max(0, width - Self.space * max(0, count - 1) - Self.least * count)
    return shown.map { ($0.color, Self.least + room * CGFloat(Double($0.bytes) / total)) }
  }
}

/// A part of the bar by name, with its size.
struct PartRow: View {
  /// Nil: it is not in the bar.
  let color: Color?
  let title: Text
  /// Under the title.
  var note: Text?
  let value: Text
  @ScaledMetric private var side: CGFloat = 12

  var body: some View {
    LabeledContent {
      value
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        RoundedRectangle(cornerRadius: 3).fill(color ?? .clear).frame(width: side, height: side)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          title
          note?.font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// Told apart by people who see few colours, in light and dark; the rows name each part as well.
enum PartColor {
  static let blue = color(light: 0x257DE0, dark: 0x338CED)
  static let orange = color(light: 0xF47230, dark: 0xE76624)
  static let green = color(light: 0x00B894, dark: 0x00A888)
  static let yellow = color(light: 0xF2A600, dark: 0xD28E05)
  static let gray = Color(uiColor: .systemGray)

  private static func color(light: UInt32, dark: UInt32) -> Color {
    func color(_ hex: UInt32) -> UIColor {
      UIColor(
        red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1)
    }
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
  }
}
