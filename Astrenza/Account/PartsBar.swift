import AstrenzaDesign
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
    .background(.control)
    .clipShape(.rect(cornerRadius: Corner.small))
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
        RoundedRectangle(cornerRadius: Corner.small).fill(color ?? .clear).frame(width: side, height: side)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          title
          note?.font(.role(.detail)).foregroundStyle(.textSecondary)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// The app's violet and four that every eye can tell from it and from each other, whichever of them meet in the bar: also
/// one that sees few colours, in light and dark. A blue or a yellow could not be told from the violet or the orange. The
/// rows name each part as well.
enum PartColor {
  /// Whatever accent was chosen: one of the others could be taken for the orange or the pink beside it.
  static let violet = Accent.violet.fill.color
  static let orange = color(light: 0xE8590C, dark: 0xD9480F)
  static let green = color(light: 0x12A86B, dark: 0x43B966)
  static let pink = color(light: 0xC2379B, dark: 0xC344AE)
  static let blue = color(light: 0x1971C2, dark: 0x4DABF7)
  static let gray = color(light: 0x636366, dark: 0xAEAEB2)

  private static func color(light: UInt32, dark: UInt32) -> Color {
    func color(_ hex: UInt32) -> UIColor {
      UIColor(
        red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1)
    }
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
  }
}
