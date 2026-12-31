import Observation
import QuartzCore
import SwiftUI
import UIKit

/// The start of the app: what it shows, until when, and how long the app took under it, which waits for nothing here.
@MainActor @Observable
final class LaunchRun {
  /// Home's posts stand.
  struct Stood: Equatable {
    /// Since when, on the clock of `CACurrentMediaTime`.
    let time: Double
    /// How long that took since the user opened the app; nil: nobody can say.
    let seconds: Double?
  }

  /// Nil: only the plain background, until Home stands.
  let plan: LaunchPlan?
  private(set) var cover: LaunchCover
  private(set) var stood: Stood?
  /// Whether Home's posts are still to come, also once the cover has gone. They are not when something else was seen
  /// first, or the app was left: then this start has no length.
  private(set) var isWatching: Bool
  /// The Home this start opens.
  @ObservationIgnored private var home: HomeFirst?
  /// When its first frame came, or was made.
  @ObservationIgnored private var began = CACurrentMediaTime()
  /// What it was chosen by; nil: nothing is written down of this start.
  @ObservationIgnored private let moment: LaunchMoment?
  /// Where the diary is; nil: nothing at all is written down.
  @ObservationIgnored private let defaults: UserDefaults?
  /// Where what was seen of it is counted.
  @ObservationIgnored private let farSide: FarSide
  @ObservationIgnored private var shown: Set<AppSurprise> = []
  @ObservationIgnored private var isOver = false

  /// The app starts once; another window, or one that comes back, has no start screen.
  private static var isTaken = false

  convenience init() {
    let isFirst = !Self.isTaken
    Self.isTaken = true
    #if DEBUG
      if let fixture = LaunchFixture.fromLaunchArguments() {
        self.init(plan: isFirst ? fixture.plan : nil, moment: nil, defaults: nil)
        return
      }
    #endif
    let moment = isFirst ? LaunchMoment.now : nil
    var dice = SystemRandomNumberGenerator()
    // With VoiceOver there is nothing to look at, and Home comes as soon as it can.
    let isSeen = !UIAccessibility.isVoiceOverRunning
    self.init(plan: isSeen ? moment?.plan(using: &dice) : nil, moment: moment)
  }

  init(plan: LaunchPlan?, moment: LaunchMoment?, defaults: UserDefaults? = .standard, farSide: FarSide? = nil) {
    (self.plan, self.moment, self.defaults, self.farSide) = (plan, moment, defaults, farSide ?? .shared)
    isWatching = plan != nil || moment != nil
    cover =
      plan.map {
        let leaves = $0.isStill ? LaunchTimes.still : $0.leaves(by: $0.opening)
        // A little later than the last frame, which shows nothing any more.
        return LaunchCover(stands: .seconds($0.stands), leaves: .seconds(leaves + 0.05))
      } ?? LaunchCover()
  }

  private var now: Duration { .seconds(CACurrentMediaTime() - began) }

  func firstFrameCame(at time: Double) { began = time }

  /// Changes the cover as what is under it and the time say, until it is gone or something under it changes.
  func follow(_ under: LaunchCover.Under) async {
    if under == .wanted { isWatching = false }
    while !Task.isCancelled {
      let next = change { $0.update(over: under, at: now) }
      guard let next else { return }
      try? await Task.sleep(for: next - now)
    }
  }

  func tap() {
    guard change({ $0.tap(at: now) }) != nil else { return }
    Task { await follow(.opening) }
  }

  /// Since when Home's posts stand, for a start that still waits for them. The first Home it is asked about is its own:
  /// that of an account opened after it says nothing about how long the app took.
  func homeStood(_ shown: HomeFirst?) -> Double? {
    guard isWatching, let shown else { return nil }
    if home == nil { home = shown }
    return home === shown ? shown.stood : nil
  }

  func homeStands(at time: Double) {
    guard isWatching else { return }
    isWatching = false
    let seconds = UIApplication.shared.applicationState == .background ? nil : LaunchClock.seconds(at: time)
    stood = Stood(time: time, seconds: seconds)
    // After the cover: the start took longer than that may stand, or was tapped away.
    if isOver, moment != nil { write { [stood] in if let seconds = stood?.seconds { $0.add(seconds) } } }
  }

  /// Home stands in a start that is only played (`PlayedStart`), as long after its beginning as it did at the last one.
  func homeStands(after seconds: Double?) { stood = Stood(time: CACurrentMediaTime(), seconds: seconds) }

  /// Drawn, and so seen, unless something else came over it at once.
  func showed(_ surprise: AppSurprise?) { if let surprise { shown.insert(surprise) } }

  /// It came to the front, in whichever window. Written down at once: should it crash there, nobody says that it was left.
  func appIsUsed() { write { $0.left = Date() } }

  /// Nobody looks any more, and the time runs on without the app.
  func appWasLeft() {
    isWatching = false
    if !isOver { shown = [] }
    _ = change {
      $0.drop()
      return nil
    }
    write {
      $0.left = Date()
      $0.icon = UIApplication.shared.alternateIconName
    }
  }

  private func change(_ change: (inout LaunchCover) -> Duration?) -> Duration? {
    var cover = cover
    let next = change(&cover)
    if cover.look == .going(.fading) { shown = [] }
    if cover != self.cover {
      if plan == nil, cover.look != .gone {
        withAnimation(.easeInOut(duration: LaunchTimes.fade)) { self.cover = cover }
      } else {
        self.cover = cover
      }
    }
    if cover.look == .gone { end() }
    return next
  }

  private func end() {
    guard !isOver else { return }
    isOver = true
    if LaunchTargets.shared.isPictureAway { LaunchTargets.shared.isPictureAway = false }
    guard let moment else { return }
    for surprise in shown { farSide.saw(surprise) }
    write { [plan, stood] in
      moment.write(plan?.isStill == false ? plan?.show : nil, to: &$0)
      if let seconds = stood?.seconds { $0.add(seconds) }
    }
    if let account = moment.account { Task { await LaunchOwnPlanet.prepare(for: account) } }
  }

  private func write(_ change: (inout LaunchDiary) -> Void) {
    if let defaults { LaunchDiary.change(in: defaults, change) }
  }
}

extension LaunchMoment {
  /// This start; nil: no account is there to open, and the sign-in is seen at once.
  @MainActor fileprivate static var now: LaunchMoment? {
    let (defaults, time) = (UserDefaults.standard, CACurrentMediaTime())
    LaunchClock.screenComes(at: time)
    guard let account = defaults.string(forKey: LiveAccountBackend.currentAccountKey) else { return nil }
    return LaunchMoment(
      taste: .stored(in: defaults), diary: .stored(in: defaults), date: Date(), elapsed: LaunchClock.seconds(at: time),
      account: account, isStill: Stillness.isOn)
  }
}
