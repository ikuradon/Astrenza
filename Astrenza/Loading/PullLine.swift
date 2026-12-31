import QuartzCore
import SwiftUI
import TimelineSources

extension View {
  /// Says over the top of this list what a pull came to when it brought nothing to show (docs/spec.md, "A pull").
  func saysWhatPullsBrought(_ pulls: ListPulls?, belowPill: Bool = false) -> some View {
    overlay(alignment: .top) { if let pulls { PullLine(pulls: pulls, belowPill: belowPill) } }
  }
}

/// "Nothing new", "No relay answered" or "No network", for a moment: an overlay, so it moves nothing, and a tap goes
/// through it.
private struct PullLine: View {
  let pulls: ListPulls
  /// The unread pill lies at the right of the same place, and long words would reach under it.
  let belowPill: Bool
  @ScaledMetric(relativeTo: .footnote) private var pillHeight = 34

  /// Something may come right after a pull that brought nothing: then the pill says it.
  private var said: PullResult? { belowPill && pulls.said == .nothingNew ? nil : pulls.said }

  var body: some View {
    ZStack {
      if let said {
        PullLineText(said: said)
          .padding(.top, belowPill ? pillHeight + 8 : 8)
          .padding(.horizontal, 12)
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: said)
    .allowsHitTesting(false)
    .onChange(of: pulls.said) { _, said in
      if let said { AccessibilityNotification.Announcement(said.text).post() }
    }
  }
}

private struct PullLineText: View {
  let said: PullResult
  /// Picked when the line comes, which is as wide from the start as it stays.
  @State private var moment = SmallMoment.next(of: [.linePlanet])
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// The room at the line's start in which the planet rises and sets, apart from the words.
  private static let place: CGFloat = 22

  var body: some View {
    // The words need the whole width at the large sizes, and the planet does not grow with them.
    let hasPlanet = moment == .linePlanet && said == .nothingNew && !dynamicTypeSize.isAccessibilitySize
    Text(said.text)
      .font(.footnote.weight(.semibold))
      .multilineTextAlignment(.center)
      .accessibilityIdentifier("list.pullLine")
      .padding(.leading, hasPlanet ? Self.place : 0)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .overlay(alignment: .leading) {
        if hasPlanet {
          HStack(spacing: 0) {
            // From its left edge, 8.5 points of planet each way from the middle, 20 points in.
            Surprise(.linePlanet, counts: .linePlanet).frame(width: 40)
            Spacer(minLength: 0)
          }
          .clipShape(.rect(cornerRadius: 16))
          .accessibilityHidden(true)
        }
      }
      .background(.regularMaterial, in: .rect(cornerRadius: 16))
      .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
  }
}

extension SurpriseDrawing {
  /// The planet rises from behind the line's lower edge, turns, and has set when the line goes.
  fileprivate static let linePlanet = SurpriseDrawing { middle, _ in
    let (strip, seconds) = (PlanetScene.planet(.small), SmallMoment.linePlanet.length)
    let below = 24.5
    let planet = picture(strip, at: CGPoint(x: 0.5, y: below))
    MovingView.turn(planet, through: ["contentsRect": strip.parts], lasting: Double(strip.parts.count) / 11)
    play(planet, "position.y", lasting: seconds) { time in
      let up = time.part(0.12, 0.54).out - time.part(seconds - 0.36, seconds).soft
      return (24 * (1 - up)).rounded() + 0.5
    }
    middle.addSublayer(planet)
  }
}
