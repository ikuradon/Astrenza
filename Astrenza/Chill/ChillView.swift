import SwiftUI

/// A scene of chill mode over the whole screen (docs/spec.md, "Chill mode"). It shows no buttons: a tap ends it.
struct ChillView: View {
  let end: () -> Void
  @State private var run: ChillRun
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  // Of the words on the band: one line and two.
  @ScaledMetric(relativeTo: .footnote) private var nameHeight = 18.0
  @ScaledMetric(relativeTo: .callout) private var lineHeight = 21.0

  init(_ kind: ChillKind, posts: ChillPosts, farSide: FarSide, end: @escaping () -> Void) {
    self.end = end
    _run = State(initialValue: ChillRun(kind, posts: posts, farSide: farSide))
  }

  private struct Way: Equatable {
    let isInFront: Bool
    let isStill: Bool
    /// Of a still picture, which stands for a minute: turned round, it begins anew.
    let place: ChillPlace?
  }

  var body: some View {
    GeometryReader { page in
      Button(action: run.end) { scene }
        .buttonStyle(WholeScreenStyle())
        .ignoresSafeArea()
        // Where it has no room of its own, as beside the camera, taking it away would move what lies under this.
        .statusBarHidden(page.safeAreaInsets.top > 40)
    }
    .persistentSystemOverlays(.hidden)
    .accessibilityIgnoresInvertColors()
    .presentationBackground(.clear)
    .modifier(ChillSpoken(run: run))
    .onChange(of: run.isOver) { _, isOver in if isOver { end() } }
  }

  private var scene: some View {
    GeometryReader { screen in
      let place = ChillPlace(on: screen.size, words: nameHeight + lineHeight * 2)
      let isStill = reduceMotion || LowPower.shared.isOn
      let over = run.over
      ZStack(alignment: .topLeading) {
        if let picture = run.picture {
          Image(decorative: picture, scale: 1).resizable().interpolation(.none)
        }
        if let words = over.words, let band = over.band {
          ChillWords(words: words, cell: place.cell)
            .frame(width: CGFloat(ChillBand.width) * place.cell, height: CGFloat(band.rows) * place.cell)
            .offset(x: CGFloat(band.left) * place.cell, y: CGFloat(band.top) * place.cell)
            .opacity(over.open * (1 - over.dark * 0.45))
        }
      }
      .frame(width: place.size.width, height: place.size.height, alignment: .topLeading)
      .clipped()
      .position(x: screen.size.width / 2, y: screen.size.height / 2)
      .background(Color.black.opacity(place.isWhole ? over.open : 0))
      .task(id: Way(isInFront: scenePhase == .active, isStill: isStill, place: isStill ? place : nil)) {
        if scenePhase == .active { await run.run(isStill: isStill) }
      }
      .onChange(of: place, initial: true) { run.bandPlace = place.band }
    }
  }
}

/// The whole screen takes the tap and does not look like a button.
private struct WholeScreenStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(.rect) }
}

/// All of it is one thing for VoiceOver: what is to be seen, the time and the post on it, and how to end it.
private struct ChillSpoken: ViewModifier {
  let run: ChillRun

  func body(content: Content) -> some View {
    content
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(run.kind.title))
      .accessibilityValue(Text(verbatim: value))
      .accessibilityHint("Ends the scene.")
      .accessibilityAction { run.end() }
      .accessibilityAction(named: "End") { run.end() }
      .accessibilityAction(.escape) { run.end() }
      .accessibilityIdentifier("chill.screen")
  }

  private var value: String {
    var parts: [String] = []
    if run.tellsTime { parts.append(Date().formatted(date: .omitted, time: .shortened)) }
    if case .post(let post) = run.over.words { parts += [post.name, post.text] }
    return parts.formatted(.list(type: .and, width: .narrow))
  }
}

private struct ChillWords: View {
  let words: ChillTalk.Words
  let cell: CGFloat

  var body: some View {
    Group {
      switch words {
      case .howToEnd:
        Text("Tap anywhere to end").font(.callout).multilineTextAlignment(.center).lineLimit(2)
          .padding(.horizontal, cell * 3)
      case .post(let post):
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: post.name).font(.footnote.weight(.semibold)).lineLimit(1).opacity(0.72)
          Text(verbatim: post.text).font(.callout).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Beside the planet of who wrote it.
        .padding(.leading, cell * 20).padding(.trailing, cell * 3)
      }
    }
    .foregroundStyle(.white)
  }
}
