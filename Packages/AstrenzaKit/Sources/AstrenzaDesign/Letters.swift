import SwiftUI

/// Every kind of text in the app, by what it says (docs/design-system.md). All of them grow with the text size, none is
/// smaller than `least` at the default one.
public enum Letters: String, CaseIterable, Sendable {
  // What somebody wrote.
  case openedText, postText, quotedText
  // Who they are.
  case profileName, personName, rowName
  // What a row says itself: who did what, what a tap opens.
  case rowText
  // What stands beside it.
  case detail, detailStrong, note, badge, smallest
  // To be compared letter by letter.
  case key, relayAddress
  // Numbers a page is about.
  case total, amount
  // What the app says and offers.
  case noticeTitle, noticeText, rowAction, banner, control, action

  /// No text is smaller at the default text size, and none shrinks below it there.
  public static let least: CGFloat = 11

  public var style: Font.TextStyle {
    switch self {
    case .total: .title2
    case .openedText, .profileName, .amount: .title3
    case .personName, .noticeTitle, .action: .headline
    case .postText: .body
    case .relayAddress, .rowAction, .banner: .callout
    case .quotedText, .rowName, .rowText, .noticeText, .control: .subheadline
    case .detail, .detailStrong: .footnote
    case .note, .badge, .key: .caption
    case .smallest: .caption2
    }
  }

  /// `nil`: the style's own.
  public var weight: Font.Weight? {
    switch self {
    case .profileName, .total, .amount: .bold
    case .rowName, .detailStrong, .badge, .control: .semibold
    case .rowAction: .medium
    default: nil
    }
  }

  public var font: Font {
    let font = Font.system(style, design: self == .key || self == .relayAddress ? .monospaced : nil)
    return weight.map(font.weight) ?? font
  }

  /// Its points at the default text size.
  public var size: CGFloat {
    switch style {
    case .title2: 22
    case .title3: 20
    case .headline, .body: 17
    case .callout: 16
    case .subheadline: 15
    case .footnote: 13
    case .caption: 12
    default: 11
    }
  }
}

extension Font {
  public static func role(_ letters: Letters) -> Font { letters.font }
}

/// How large the text of a place may grow that cannot grow with it. Everything else takes every size.
public enum GrowthLimit: Sendable {
  /// A button that stands beside something else on one line.
  case control
  /// A row of tools, and what stands over the keyboard.
  case tool
  /// What covers something that is being read or looked at.
  case overlay

  public var size: DynamicTypeSize {
    switch self {
    case .control: .xxLarge
    case .tool: .xxxLarge
    case .overlay: .accessibility1
    }
  }
}

extension View {
  public func grows(to limit: GrowthLimit) -> some View { dynamicTypeSize(...limit.size) }

  /// For a line that has to stay one: too long, it shrinks a little before it is cut, and never below `Letters.least`.
  /// `toFit`: a number, which is not cut as long as it can be read.
  public func shrinks(_ letters: Letters, toFit: Bool = false) -> some View {
    modifier(Shrinking(toFit: toFit, size: ScaledMetric(wrappedValue: letters.size, relativeTo: letters.style)))
  }
}

private struct Shrinking: ViewModifier {
  let toFit: Bool
  @ScaledMetric var size: CGFloat

  init(toFit: Bool, size: ScaledMetric<CGFloat>) {
    self.toFit = toFit
    _size = size
  }

  func body(content: Content) -> some View {
    content.minimumScaleFactor(Letters.shrinking(from: size, toFit: toFit))
  }
}

extension Letters {
  /// The smallest share of its size a text of `size` points may shrink to.
  static func shrinking(from size: CGFloat, toFit: Bool = false) -> CGFloat {
    min(1, max(toFit ? 0 : 0.7, least / size))
  }
}
