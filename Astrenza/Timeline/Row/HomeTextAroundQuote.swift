import HomeTimeline
import NostrKit
import SwiftUI

/// The text of a post whose quote has words after it, with the quote card where the post names it (docs/spec.md, "A post
/// in a list"). An opened post shows all of it. In a list the two texts fold as one does: ten lines together, then "Read
/// more", which stands under the text that ends there; when that is the one before the card, the other is not drawn.
///
/// Where it folds depends on the text, the width and the Dynamic Type size alone, never on the card, so it is known in
/// the first measure.
struct HomeTextAroundQuote: View {
  let post: HomePost
  let row: EventID
  let isOpened: Bool
  @ScaledMetric(relativeTo: .subheadline) private var moreHeight = TimelineLayoutPolicy.readMoreHeight
  @Environment(\.rowLook) private var look
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    if isOpened {
      ForEach(Array(post.blocks.enumerated()), id: \.offset) { index, block in
        switch block {
        case .text(let runs):
          spoken(
            HomePostText(post: post, stretch: runs, length: .full, style: .title3, font: .title3),
            if: index == firstText)
        case .quote:
          HomeQuoteCard(post: post, row: row)
        }
      }
    } else {
      folded
    }
  }

  private var folded: some View {
    let lines = TimelineLayoutPolicy.postLineLimit
    let (before, after) = sides
    return HomeFoldAroundLayout(spacing: look.bodySpacing) {
      if !before.isEmpty {
        spoken(stretch(before, lines), if: true).layoutValue(key: HomeFoldPart.self, value: .before)
        measure(before).layoutValue(key: HomeFoldPart.self, value: .beforeMeasure)
      }
      HomeQuoteCard(post: post, row: row).layoutValue(key: HomeFoldPart.self, value: .card)
      // Offered no height it draws nothing: a text alone would draw a line.
      ViewThatFits(in: .vertical) {
        spoken(stretch(after, lines), if: before.isEmpty)
          .frame(minHeight: 0, idealHeight: 1, maxHeight: .infinity, alignment: .topLeading)
        Color.clear.frame(height: 0)
      }
      .layoutValue(key: HomeFoldPart.self, value: .after)
      measure(after).layoutValue(key: HomeFoldPart.self, value: .afterMeasure)
      Text(verbatim: " ")
        .font(.body)
        .lineLimit(lines, reservesSpace: true)
        .hidden()
        .accessibilityHidden(true)
        .layoutValue(key: HomeFoldPart.self, value: .room)
      ViewThatFits(in: .vertical) {
        Button {
          actions.openNote(post.name)
        } label: {
          Text("Read more")
            .font(.subheadline)
            .foregroundStyle(.tint)
            .frame(height: moreHeight, alignment: .bottomLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Color.clear.frame(height: 0)
      }
      .layoutValue(key: HomeFoldPart.self, value: .more)
    }
  }

  private func stretch(_ runs: [HomeTextRun], _ lines: Int) -> HomePostText {
    HomePostText(post: post, stretch: runs, length: .fitting(lines: lines))
  }

  /// Never drawn: with one line more than the fold it says whether a text goes on, whatever its length.
  private func measure(_ runs: [HomeTextRun]) -> some View {
    stretch(runs, TimelineLayoutPolicy.postLineLimit + 1).hidden().accessibilityHidden(true)
  }

  /// VoiceOver reads the two texts as one, in the order they were written and with every link, where the first stands. A
  /// label of its own would hide the links of the text it is given to.
  @ViewBuilder private func spoken(_ text: some View, if isFirst: Bool) -> some View {
    if isFirst {
      text
        .accessibilityRepresentation {
          // In the font the words are drawn in, so that the links of the first text are where they are seen.
          HomePostText(
            post: post, length: isOpened ? .full : .fitting(lines: TimelineLayoutPolicy.postLineLimit),
            style: isOpened ? .title3 : .body, font: isOpened ? .title3 : .body)
        }
        .accessibilityIdentifier("row.text")
    } else {
      text.accessibilityHidden(true)
    }
  }

  private var firstText: Int? {
    post.blocks.firstIndex { if case .text = $0 { true } else { false } }
  }

  /// The words up to the card and those after it.
  private var sides: (before: [HomeTextRun], after: [HomeTextRun]) {
    var (sides, isAfter): ((before: [HomeTextRun], after: [HomeTextRun]), Bool) = (([], []), false)
    for block in post.blocks {
      switch block {
      case .quote: isAfter = true
      case .text(let runs): if isAfter { sides.after = runs } else { sides.before = runs }
      }
    }
    return sides
  }
}

/// Which part of a folded text a view is.
private enum HomeFoldPart: LayoutValueKey {
  case before, beforeMeasure, card, after, afterMeasure, room, more

  static let defaultValue: HomeFoldPart? = nil
}

/// The text before a quote card, the card, the text after it, and "Read more" under the text that is cut. The room of
/// the fold's lines is for both texts: the second gets what the first leaves of it. Each is measured as it is drawn. One
/// measure of the words joined would be too small, since two texts end two lines.
private struct HomeFoldAroundLayout: Layout {
  let spacing: CGFloat

  private struct Heights {
    var before: CGFloat = 0
    var card: CGFloat = 0
    var after: CGFloat = 0
    var more: CGFloat = 0
  }

  private func heights(_ width: CGFloat?, _ subviews: Subviews) -> Heights {
    func height(_ part: HomeFoldPart, in offered: CGFloat? = nil) -> CGFloat {
      subviews.first { $0[HomeFoldPart.self] == part }?
        .sizeThatFits(ProposedViewSize(width: width, height: offered)).height ?? 0
    }
    var heights = Heights(before: height(.before), card: height(.card))
    var folds = height(.beforeMeasure) > heights.before + 0.5
    if !folds {
      let room = height(.room) - heights.before + 0.5
      // A text takes a line, however little it is offered.
      let after = height(.afterMeasure, in: max(room, 0))
      if after <= room { heights.after = after }
      folds = height(.afterMeasure) > heights.after + 0.5
    }
    if folds { heights.more = height(.more, in: .infinity) }
    return heights
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let heights = heights(proposal.width, subviews)
    let texts = [heights.before, heights.after].filter { $0 > 0 }
    let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    return CGSize(
      width: width, height: texts.reduce(heights.card + heights.more) { $0 + $1 + spacing })
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let heights = heights(proposal.width, subviews)
    var top = bounds.minY
    var places: [HomeFoldPart: (top: CGFloat, height: CGFloat)] = [:]
    func put(_ part: HomeFoldPart, _ height: CGFloat) {
      places[part] = (top, height)
      top += height
    }
    let foldsBefore = heights.after == 0
    if heights.before > 0 {
      put(.before, heights.before)
      if foldsBefore { put(.more, heights.more) }
      top += spacing
    }
    put(.card, heights.card)
    if !foldsBefore {
      top += spacing
      put(.after, heights.after)
      put(.more, heights.more)
    }
    for subview in subviews {
      let place = subview[HomeFoldPart.self].flatMap { places[$0] } ?? (bounds.minY, 0)
      subview.place(
        at: CGPoint(x: bounds.minX, y: place.top),
        proposal: ProposedViewSize(width: bounds.width, height: place.height))
    }
  }
}
