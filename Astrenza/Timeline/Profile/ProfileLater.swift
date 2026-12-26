import SwiftUI

extension Animation {
  /// How a part of a profile that comes later than the rest shows itself. Nothing moves, so also with Reduce Motion.
  static let later = Animation.easeInOut(duration: ProfileTimelineModel.Times.fade)
}

/// A part of a profile's header in the box it has: when what it shows (`value`) changes, the new fades in over the old,
/// and nothing beside it changes.
struct Later<Content: View>: View {
  let value: [AnyHashable?]
  let alignment: Alignment
  @ViewBuilder let content: Content

  init(_ value: [AnyHashable?], alignment: Alignment = .topLeading, @ViewBuilder content: () -> Content) {
    self.value = value
    self.alignment = alignment
    self.content = content()
  }

  var body: some View {
    ZStack(alignment: alignment) {
      ZStack(alignment: alignment) { content }.id(value).transition(.opacity)
    }
    .animation(.later, value: value)
  }
}

/// The place of a word or two that may still come, in the grey of a header image on its way. As high as the text would
/// be in the line it stands in.
struct GreyBox: View {
  let width: CGFloat
  @ScaledMetric(relativeTo: .subheadline) private var gap = 3.5

  var body: some View {
    RoundedRectangle(cornerRadius: 4).fill(Color(.systemGray5)).frame(maxWidth: width).padding(.vertical, gap)
  }
}

/// The place of a text of `count` lines, as large as the text's box.
struct GreyLines: View {
  let count: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(0..<count, id: \.self) { line in
        GreyBox(width: line == count - 1 ? 200 : .infinity)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }
    }
    .accessibilityHidden(true)
  }
}
