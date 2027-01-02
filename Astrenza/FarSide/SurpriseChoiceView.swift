import AstrenzaDesign
import SwiftUI
import TimelineSources

/// Which look a place has: by chance, or always one of them, each with its real drawing as large as it is in the app.
struct SurpriseChoiceView: View {
  let place: SurprisePlace
  @Bindable var farSide: FarSide

  var body: some View {
    Form {
      Section {
        row(nil)
        ForEach(place.looks, id: \.self) { row($0) }
      } note: {
        Text("The real drawings, as large as they are in the app. Seen here, they do not count as found.")
      }
    }
    .navigationTitle(Text(place.title))
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: farSide.looks[.loading]) { PlanetPick.shared.prepare() }
  }

  /// Nil: by chance.
  private func row(_ look: String?) -> some View {
    let isChosen = farSide.looks[place] == look
    return Button {
      farSide.looks[place] = look
    } label: {
      HStack(spacing: 12) {
        SurpriseSample(place: place, look: look)
          .frame(width: 110)
          .accessibilityHidden(true)
        // The colour itself: in a button, the primary style is the tint.
        Text(place.name(of: look)).foregroundStyle(Color.primary).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if isChosen { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
      }
    }
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .accessibilityIdentifier("farSide.look.\(look ?? "chance")")
  }
}

@MainActor
extension SurprisePlace {
  var title: LocalizedStringKey {
    switch self {
    case .loading: "While something loads"
    case .pull: "A pull"
    case .heart: "A heart"
    case .repost: "A repost"
    }
  }

  var symbol: String {
    switch self {
    case .loading: "circle.dotted"
    case .pull: "arrow.down.to.line"
    case .heart: "heart"
    case .repost: "arrow.2.squarepath"
    }
  }

  /// What can be chosen beside chance, by the names the places know them by.
  var looks: [String] {
    switch self {
    case .loading: [Self.plain] + PlanetKind.all.map(\.name)
    case .pull: PullDrawing.all.map { $0.name }
    case .heart, .repost: [Self.plain] + SmallMoment.allCases.filter { $0.place == self }.map(\.rawValue)
    }
  }

  func name(of look: String?) -> LocalizedStringResource {
    guard let look, looks.contains(look) else { return "By chance" }
    let surprise =
      switch self {
      case .loading: AppSurprise(planet: look)
      case .pull: AppSurprise(pull: look)
      case .heart, .repost: SmallMoment(rawValue: look).flatMap(AppSurprise.init)
      }
    return surprise?.title ?? "Without a surprise"
  }
}

/// The drawing itself. It runs while its row is on the screen, again and again.
private struct SurpriseSample: View {
  let place: SurprisePlace
  let look: String?

  var body: some View {
    if let look {
      switch place {
      case .loading: PlanetSample(kind: PlanetKind.all.first { $0.name == look })
      case .pull: PullSample(drawing: PullDrawing.all.first { $0.name == look } ?? .orbit)
      case .heart, .repost: ButtonSample(place: place, moment: SmallMoment(rawValue: look))
      }
    } else {
      Image(systemName: "dice").font(.title2).foregroundStyle(.textSecondary).padding(.vertical, 8)
    }
  }
}

/// Its pictures are made beside the page, which comes at once.
private struct PlanetSample: View {
  @State private var pick: PlanetPick
  @State private var isReady = false

  init(kind: PlanetKind?) { _pick = State(initialValue: PlanetPick(.only(kind))) }

  var body: some View {
    ZStack { if isReady { LoadingPlanet(pick: pick) } }
      .frame(height: 52)
      .task {
        await pick.makeOnly()
        isReady = true
      }
  }
}

/// A pull, down and back, as far as the point at which it asks.
private struct PullSample: View {
  let drawing: PullDrawing
  @Environment(\.self) private var environment

  /// How long one pull takes with the rest after it, in seconds.
  private static let length = 3.2

  var body: some View {
    let tint = Color.accentColor.resolve(in: environment).cgColor
    TimelineView(.animation(minimumInterval: 1 / 30, paused: Stillness.isOn)) { timeline in
      let reach = Stillness.isOn ? 0.7 : Self.reach(timeline.date.timeIntervalSinceReferenceDate)
      Canvas { context, size in
        let open = reach * PullReach.threshold
        context.withCGContext { context in
          context.clip(to: CGRect(x: 0, y: 0, width: size.width, height: open))
          // Whole pixels for every cell, as under the finger.
          context.setShouldAntialias(false)
          context.translateBy(x: size.width / 2, y: 0)
          let canvas = PullCanvas(context: context, open: open, tint: tint, isOnPicture: false)
          if open > 0 { drawing.draw(canvas, reach) }
        }
      }
    }
    .frame(height: PullReach.threshold)
  }

  private static func reach(_ time: TimeInterval) -> CGFloat {
    let time = time.truncatingRemainder(dividingBy: length)
    return time.part(0.2, 1.3).soft - time.part(2, 2.7).soft
  }
}

/// A heart or a repost that is tapped every two seconds.
private struct ButtonSample: View {
  let place: SurprisePlace
  /// Nil: the usual look.
  let moment: SmallMoment?
  @State private var plays: SmallMoment?
  @State private var taps = 0

  var body: some View {
    Image(systemName: place == .heart ? "heart.fill" : "arrow.2.squarepath")
      .font(HomeActionBar.font)
      .foregroundStyle(place == .heart ? .likeSign : .doneSign)
      .symbolEffect(.bounce, value: place == .heart ? taps : 0)
      .plays(plays, counts: false)
      .frame(height: 44)
      .task(id: LowPower.shared.isOn) {
        while !Task.isCancelled, !Stillness.isOn {
          try? await Task.sleep(for: .seconds(1.4))
          taps += 1
          plays = moment
          try? await Task.sleep(for: .seconds(moment?.length ?? 0.6))
          plays = nil
        }
      }
  }
}
