import Observation
import SwiftUI
import UIKit

/// How high the composer's sheet stands (docs/spec.md, "The composer"; decision 0016): as high as what is in it needs,
/// growing with it, until the hand chooses low or full. All heights are of what is seen above the keyboard.
@MainActor @Observable
final class ComposerSheet {
  enum Height { case low, full }

  /// How high the sheet is to be. Changed with the finger, and else with an animation.
  private(set) var height: CGFloat = 222
  /// It takes all there is, however much that is.
  private(set) var isFull = false
  /// How many lines of the answered post there is room for; with none it does not show.
  private(set) var answeredLines = 0
  /// Low and full are two heights: with the largest text or many parts they can be one.
  private(set) var canMove = true
  private(set) var hasKeyboard = false

  /// What the hand chose. It counts until the composer closes.
  @ObservationIgnored private var chosen: Height?
  /// Where the finger took it.
  @ObservationIgnored private var start: CGFloat?
  /// The most that was needed: the sheet does not shrink under somebody's hands.
  @ObservationIgnored private var grown: CGFloat = 0
  /// Something lies over all of it, which needs the room: a picture shown large.
  @ObservationIgnored private var isCovered = false
  /// On a phone held sideways a sheet takes the whole screen, whatever height it is given.
  @ObservationIgnored private var isSideways = false

  /// What stands around the text, each measured where it is. None of it depends on how high the sheet is. The line of the
  /// people told is none of them: its room is always counted, or the text would move when it comes.
  enum Part { case before, lines, pictures, quote, after, banners }
  @ObservationIgnored private var parts: [Part: CGFloat] = [:]
  @ObservationIgnored private var text: CGFloat = 0
  @ObservationIgnored private var line: CGFloat = 22
  @ObservationIgnored private(set) var most: CGFloat = 800

  /// Less is no other height.
  static let step: CGFloat = 40
  static let margin: CGFloat = 16
  /// A sheet's title row, which does not grow with the text either.
  private static let title: CGFloat = 70
  /// The editor's own margin over its text.
  static let inset: CGFloat = 8
  /// The system draws a sheet that is not full a little smaller.
  private static let scale: CGFloat = 0.96

  private var rest: CGFloat {
    let around = parts.values.reduce(0, +) - (parts[.lines, default: 0] > 0 ? 0 : Self.inset)
    let line = isSideways ? 0 : ComposerPeopleLine.height
    return Self.title + Self.margin + around + line + ComposerToolBar.height
  }

  /// Three lines to write in, the editor's margins, and as much of the next one as says that there is more.
  private var low: CGFloat { rest + 3 * line + 30 }

  /// With a free line, so that the text has not to scroll before the sheet has grown for the next one.
  private var needed: CGFloat { max(low, rest + text + line) }

  /// How many lines of the answered post three lines to write in leave room for. It comes when the hand makes the sheet
  /// full, where one line of it beside one that is written will do, too, and by itself only sideways, where the hand has
  /// no choice.
  private func roomForAnswered(byHand: Bool) -> Int {
    let left = most * Self.scale - rest - 2 * Self.inset
    // Its author's line stands over them, and a space under them.
    func lines(beside written: CGFloat) -> Int { max(0, Int((left - (written + 1) * line - 20) / line)) }
    guard byHand || isSideways else { return 0 }
    return max(lines(beside: 3), byHand ? min(1, lines(beside: 1)) : 0)
  }

  // MARK: What is in it

  func measured(text: CGFloat) { set(\.text, text) }
  func measured(line: CGFloat) { set(\.line, line) }

  /// A full sheet presses its parts together: there one can only turn out to need more, or be gone.
  func measured(_ part: Part, _ height: CGFloat) {
    let old = parts[part, default: 0]
    let height = isFull && height > 0 ? max(height, old) : height
    guard abs(height - old) > 0.5 else { return }
    parts[part] = height
    fit()
  }

  /// Where the room ends: at the keyboard or the end of the screen.
  func measured(end: CGFloat, hasKeyboard: Bool) {
    let (top, screen) = Self.window
    // While it slides away the end is anywhere.
    guard end > screen / 3, end <= screen else { return }
    let most = (end - top) / Self.scale
    guard abs(most - self.most) > 1 || hasKeyboard != self.hasKeyboard else { return }
    (self.most, self.hasKeyboard) = (most, hasKeyboard)
    fit()
  }

  func cover(_ isCovered: Bool) { set(\.isCovered, isCovered) }
  func turn(sideways: Bool) { set(\.isSideways, sideways) }

  private func set<Value: Equatable>(_ part: ReferenceWritableKeyPath<ComposerSheet, Value>, _ new: Value) {
    guard self[keyPath: part] != new else { return }
    self[keyPath: part] = new
    fit()
  }

  private func fit() {
    grown = max(grown, needed)
    guard start == nil else { return }
    let wanted =
      switch chosen {
      case .full: most
      case .low: low
      case nil: grown
      }
    let (new, wasFull) = (isCovered || isSideways ? most : min(most, wanted), isFull)
    let canMove = !isSideways && low < most - Self.step
    if canMove != self.canMove { self.canMove = canMove }
    if (new >= most) != isFull { isFull.toggle() }
    show(roomForAnswered(byHand: chosen == .full))
    guard abs(new - height) > 0.5 else { return }
    // A full one stays so while the keyboard comes and goes.
    if wasFull, isFull { height = new } else { withAnimation(.snappy(duration: 0.3)) { height = new } }
  }

  private func show(_ answeredLines: Int) {
    guard answeredLines != self.answeredLines else { return }
    withAnimation(.snappy) { self.answeredLines = answeredLines }
  }

  // MARK: The hand

  /// What a pull does.
  enum Pull { case moves, closes, nothing }

  func pull(down: Bool) -> Pull {
    if isCovered { return .nothing }
    if down { return canMove && height > low + Self.step ? .moves : .closes }
    return canMove && height < most ? .moves : .nothing
  }

  func pulled(by distance: CGFloat) {
    let from = start ?? height
    start = from
    if isFull { isFull = false }
    height = min(most, max(low, from - distance))
    show(height > (low + most) / 2 ? roomForAnswered(byHand: true) : 0)
  }

  /// Up is full and down is low, from wherever it was; back where it began changes nothing.
  func letGo(speed: CGFloat) {
    guard let from = start else { return }
    start = nil
    let going = height - speed * 0.1
    if going > from + Self.step { chosen = .full } else if going < from - Self.step { chosen = .low }
    fit()
  }

  func choose(_ height: Height) {
    guard start == nil else { return }
    chosen = height
    fit()
  }

  private static var window: (top: CGFloat, height: CGFloat) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let window = scenes.first?.keyWindow else { return (0, .infinity) }
    return (window.safeAreaInsets.top, window.bounds.height)
  }
}

extension View {
  /// Gives the composer's sheet its height, the handle and the pulls. `underHandle`: a button stands right under it.
  func stands(
    as sheet: ComposerSheet, underHandle: Bool, mayClose: Bool, close: @escaping () -> Void
  ) -> some View {
    modifier(ComposerSheetStand(sheet: sheet, underHandle: underHandle, mayClose: mayClose, close: close))
  }
}

private struct ComposerSheetStand: ViewModifier {
  let sheet: ComposerSheet
  let underHandle: Bool
  let mayClose: Bool
  let close: () -> Void
  @ScaledMetric(relativeTo: .body) private var line = 22.0
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: [CGFloat].self) { view in
        [view.frame(in: .global).maxY, view.safeAreaInsets.bottom]
      } action: { measured in
        // More than the home indicator.
        sheet.measured(end: measured[0], hasKeyboard: measured[1] > 100)
      }
      .onChange(of: line, initial: true) { sheet.measured(line: line) }
      .onChange(of: verticalSizeClass, initial: true) { sheet.turn(sideways: verticalSizeClass == .compact) }
      // Before the pulls, which begin on it too.
      .overlay(alignment: .top) { if sheet.canMove { ComposerSheetHandle(sheet: sheet, isLow: underHandle) } }
      .gesture(ComposerSheetPull(sheet: sheet))
      .gesture(ComposerSheetPull(sheet: sheet) { if mayClose { close() } })
      .modifier(ComposerSheetDetent(height: sheet.height, sheet: sheet))
      // Its own one is of no use with one height.
      .presentationDragIndicator(.hidden)
      // Glass would show the timeline behind what is written.
      .presentationBackground(Color(.systemBackground))
  }
}

/// The height as the one the system knows. With a second one it would put the sheet to the higher of them as soon as the
/// keyboard is there, and it does not animate a change (iOS 27.3): this is asked for every step of one.
private struct ComposerSheetDetent: ViewModifier, Animatable {
  var height: CGFloat
  let sheet: ComposerSheet

  nonisolated var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  func body(content: Content) -> some View {
    content.presentationDetents([.height(isFull ? 10_000 : height - extra)])
  }

  private var isFull: Bool { sheet.isFull && height >= sheet.most - 1 }

  /// Over the keyboard the system leaves the room of the home indicator again, less its own margin.
  private var extra: CGFloat { sheet.hasKeyboard ? 28 : 0 }
}

/// Where the system has its handle, for a tap and for VoiceOver.
private struct ComposerSheetHandle: View {
  let sheet: ComposerSheet
  /// It ends where the title's button begins: a tap on that one's edge would move the sheet. It is wider for that.
  let isLow: Bool

  var body: some View {
    Button {
      sheet.choose(sheet.isFull ? .low : .full)
    } label: {
      Capsule()
        .fill(Color(.tertiaryLabel))
        .frame(width: 36, height: 5)
        .padding(.top, 5)
        .frame(width: isLow ? 140 : 80, height: isLow ? 16 : 28, alignment: .top)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Height of the composer")
    .accessibilityValue(
      sheet.isFull
        ? Text("Full height", comment: "How high the composer is, read by VoiceOver")
        : Text("Low", comment: "How high the composer is, read by VoiceOver")
    )
    .accessibilityAdjustableAction { sheet.choose($0 == .increment ? .full : .low) }
    .accessibilityIdentifier("composer.height")
  }
}
