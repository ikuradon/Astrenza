import AstrenzaDesign
import QuartzCore
import SwiftUI
import UIKit

/// The start screen: `plan` on a stage of its own (`LaunchStage`).
struct LaunchScreen: UIViewRepresentable {
  let plan: LaunchPlan
  let launch: LaunchRun
  let look: LaunchCover.Look
  let stood: LaunchRun.Stood?

  func makeUIView(context: Context) -> LaunchScreenView {
    let view = LaunchScreenView(plan: plan)
    view.firstFrameCame = { [weak launch] in launch?.firstFrameCame(at: $0) }
    view.wasTapped = { [weak launch] in launch?.tap() }
    view.showed = { [weak launch] in launch?.showed($0) }
    return view
  }

  func updateUIView(_ view: LaunchScreenView, context: Context) { view.update(look, stood: stood) }
}

final class LaunchScreenView: UIView {
  private let plan: LaunchPlan
  var firstFrameCame: (Double) -> Void = { _ in }
  var wasTapped: () -> Void = {}
  /// What is seen on it, as it comes.
  var showed: (AppSurprise?) -> Void = { _ in }

  /// Nil until the first layout on the screen.
  private(set) var stage: LaunchStage?
  private var drawing: (any LaunchDrawing)?
  private var parts: LaunchParts?
  /// When the first frame came; 0: it has not.
  private var began = 0.0
  private let made = CACurrentMediaTime()
  private var isStale = false
  private var stood: LaunchRun.Stood?
  /// Since when it says what it waits for.
  private var said: Double?
  private var going: (way: LaunchCover.Way, stretch: LaunchStage.Stretch)?

  init(plan: LaunchPlan) {
    self.plan = plan
    super.init(frame: .zero)
    backgroundColor = .clear
    clipsToBounds = true
    registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, AccentTrait.self,
    ]) { (view: LaunchScreenView, _) in
      view.isStale = true
      view.setNeedsLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let window, bounds.width > 0, bounds.height > 0 else { return }
    // What the settings say of the look came to the window in this same layout (`WindowLook`). Without this the
    // first drawing could be in the phone's, and all of it be drawn twice.
    if stage == nil { window.updateTraitsIfNeeded() }
    if isStale || stage?.filled != bounds.size { build() }
  }

  /// Touching the screen is enough.
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { wasTapped() }

  func update(_ look: LaunchCover.Look, stood: LaunchRun.Stood?) {
    if let stood, self.stood == nil {
      self.stood = stood
      without { drawing?.homeStands(at: now, after: stood.seconds) }
    }
    if look == .words, said == nil {
      said = now
      without { say() }
    }
    if case .going(let way) = look, going == nil {
      // From the next frame on.
      let start = now + 1 / 60
      going = (way, LaunchStage.Stretch(start: start, length: length(of: way)))
      without { leave() }
    }
  }

  /// In seconds since the first frame.
  private var now: Double {
    let time = CACurrentMediaTime()
    guard began == 0 else { return time - began }
    // What was set on the first frame began with it; that is written into it then.
    began = layer.animation(forKey: Self.first)?.beginTime ?? 0
    if began == 0 { began = made }
    stage?.began = began
    firstFrameCame(began)
    return time - began
  }

  private static let first = "firstFrame"

  private final class FirstFrame: NSObject, CAAnimationDelegate {
    let came: () -> Void
    init(_ came: @escaping () -> Void) { self.came = came }
    func animationDidStart(_ animation: CAAnimation) { came() }
  }

  private func without(animations change: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.commit()
  }

  // MARK: - Drawing

  /// Draws all of it, also once more when the screen turns or changes its colours: everything goes on where it was.
  private func build() {
    isStale = false
    without {
      stage?.layer.removeFromSuperlayer()
      let stage = LaunchStage(
        colors: LaunchColors(traitCollection, tint: .appAccent), textScale: textScale,
        stillAt: plan.isStill ? Self.pose : nil,
        typeset: { [traitCollection] in LaunchType($0, $1, $2, $3, $4, traitCollection) })
      if began != 0 { stage.began = began }
      stage.fill(bounds.size)
      self.stage = stage
      draw(on: stage)
      layer.addSublayer(stage.layer)
      if began == 0 {
        let first = CABasicAnimation(keyPath: "zPosition")
        first.duration = LaunchStage.life
        first.isRemovedOnCompletion = false
        first.delegate = FirstFrame { [weak self] in _ = self?.now }
        layer.add(first, forKey: Self.first)
      }
      if stood != nil { drawing?.homeStands(at: now, after: stood?.seconds) }
      if said != nil { say() }
      if going != nil { leave() }
    }
  }

  /// The moment of the everyday start that the still picture shows, everything in its place.
  private static let pose = 9.53

  private func draw(on stage: LaunchStage) {
    (drawing, parts) = (nil, nil)
    switch plan.show {
    case .start(let start):
      parts = start.parts(
        on: stage, intro: plan.isStill ? 0.1 : plan.intro, face: plan.isStill ? -81 : plan.face, plan.icon,
        hasRiceCake: plan.hasRiceCake)
      if plan.isStill {
        stage.fade(from: 0, to: 1, LaunchStage.Stretch(start: 0, length: 0.2), [stage.scene, stage.words])
      } else {
        showed(AppSurprise(plan.show))
        if plan.hasRiceCake { showed(.riceCake) }
      }
    case .joke(let joke):
      drawing = joke.drawing(on: stage, plan)
      // The user's planet is not there any more: an everyday start instead.
      if drawing == nil { parts = LightStart(stage, intro: plan.intro, face: plan.face).parts }
      showed(drawing == nil ? .light : AppSurprise(joke))
    }
  }

  private var textScale: Double {
    min(max(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traitCollection) / 100, 0.8), 1.6)
  }

  private func say() {
    guard let stage, let said else { return }
    let place = drawing?.waiting ?? LaunchLine.usual
    let text = stage.text(String(localized: "Opening your posts"), 16, at: place)
    stage.words.addSublayer(text)
    stage.fade(from: 0, to: 1, LaunchStage.Stretch(start: said, length: 0.2), [text])
  }

  // MARK: - Going

  private var opening: LaunchOpening { plan.opening == .pill && pill == nil ? plan.otherOpening : plan.opening }

  /// Where the count of unread posts stands, in the window. A start that is only played has one in its usual place.
  private var pill: CGRect? {
    let usual = CGRect(x: bounds.maxX - 74, y: safeAreaInsets.top + 60, width: 58, height: 30)
    return LaunchTargets.shared.pill ?? (plan.played == nil ? nil : usual)
  }

  private func length(of way: LaunchCover.Way) -> Double {
    switch way {
    case .opening: plan.isStill ? LaunchTimes.still : plan.leaves(by: opening)
    case .tapped: LaunchTimes.tapped
    case .fading: LaunchTimes.fade
    }
  }

  private func leave() {
    guard let stage, let going else { return }
    guard going.way == .opening, !plan.isStill else {
      return stage.fade(from: 1, to: 0, going.stretch, [stage.layer])
    }
    let place = { [layer] (rect: CGRect?) in rect.map { stage.layer.convert(self.convert($0, from: nil), from: layer) }
    }
    if let parts {
      showed(AppSurprise(opening))
      return opening.open(stage, parts, going.stretch, pill: place(pill))
    }
    // Over another page than Home it has no picture to land on.
    guard let own = drawing as? OwnPlanetJoke, plan.played == nil, let picture = place(LaunchTargets.shared.picture)
    else {
      drawing?.leave(going.stretch)
      return
    }
    LaunchTargets.shared.isPictureAway = true
    own.leave(going.stretch, to: picture)
  }
}

extension LaunchStart {
  @MainActor
  func parts(
    on stage: LaunchStage, intro: Double, face: Double, _ icon: AppIcon, hasRiceCake: Bool = false
  ) -> LaunchParts {
    let parts =
      switch self {
      case .light: LightStart(stage, intro: intro, face: face).parts
      case .stars: StarsStart(stage, intro: intro, face: face).parts
      case .moon: MoonStart(stage, intro: intro, face: face).parts
      case .icon: IconStart(stage, intro: intro, face: face, icon: icon).parts
      }
    return hasRiceCake ? RiceCake.put(on: parts, stage, intro: intro) : parts
  }
}

extension LaunchJoke {
  @MainActor
  func drawing(on stage: LaunchStage, _ plan: LaunchPlan) -> (any LaunchDrawing)? {
    switch self {
    case .race:
      // Its time goes on from the first frame, also when it is drawn once more, as after a turn of the phone.
      RaceJoke(
        stage, ahead: plan.ahead(at: stage.began == 0 ? CACurrentMediaTime() : stage.began), least: plan.stands,
        face: plan.face, round: plan.round)
    case .blazing: BlazingJoke(stage, isPlayed: plan.played != nil)
    case .over: OverJoke(stage)
    case .own: plan.account.flatMap { LaunchOwnPlanet.stored(for: $0) }.map { OwnPlanetJoke(stage, own: $0) }
    case .tonight: TonightJoke(stage, moon: SkyMoon(on: plan.date, in: plan.zone))
    case .nightcap: NightcapJoke(stage)
    case .sunrise: SunriseJoke(stage, year: LaunchDay(plan.date, in: plan.zone).year)
    }
  }
}

extension LaunchPlan {
  /// How long the app had been opening at `time`, when the start came; nil: nobody can say. One that is only played
  /// begins at 0 and counts up to what the last start took.
  @MainActor
  fileprivate func ahead(at time: Double) -> Double? {
    guard let played else { return LaunchClock.seconds(at: time) }
    return played.seconds.map { _ in 0 }
  }
}

extension LaunchColors {
  init(_ traits: UITraitCollection, tint: UIColor) {
    let isDark = traits.userInterfaceStyle == .dark
    self.init(
      paper: LaunchColor(.systemBackground, traits), tint: LaunchColor(tint, traits),
      ink: LaunchColor(isDark ? 0xF2F2F4 : 0x151517), quiet: LaunchColor(isDark ? 0x98989F : 0x6B6B70), isDark: isDark)
  }
}

extension LaunchColor {
  fileprivate init(_ color: UIColor, _ traits: UITraitCollection) {
    var (red, green, blue, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    let hex = [red, green, blue].reduce(UInt32(0)) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
    self.init(hex)
  }
}

extension LaunchType {
  /// In the system's font, wrapped at `width`.
  init?(
    _ text: String, _ size: Double, _ isBold: Bool, _ color: LaunchColor, _ width: Double, _ traits: UITraitCollection
  ) {
    let font = UIFont.systemFont(ofSize: size, weight: isBold ? .semibold : .regular)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let line = NSAttributedString(
      string: text,
      attributes: [.font: font, .foregroundColor: UIColor(cgColor: color.cgColor), .paragraphStyle: style])
    let room = line.boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil)
    let bounds = CGRect(x: 0, y: 0, width: room.width.rounded(.up), height: room.height.rounded(.up))
    guard !bounds.isEmpty else { return nil }
    let image = UIGraphicsImageRenderer(bounds: bounds, format: UIGraphicsImageRendererFormat(for: traits)).image { _ in
      line.draw(with: bounds, options: .usesLineFragmentOrigin, context: nil)
    }
    guard let picture = image.cgImage else { return nil }
    self.init(picture: picture, size: bounds.size, baseline: font.ascender)
  }
}
