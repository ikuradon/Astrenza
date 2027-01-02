import AstrenzaDesign
import NostrKit
import SwiftUI
import TimelineSources

/// "The far side of the moon" (docs/spec.md): how the app starts and which of its small surprises come. A page to play
/// with: nothing on it changes what is read or sent.
struct FarSideView: View {
  @Bindable var farSide: FarSide
  /// The one shown: a start can show its planet.
  let account: PublicKey
  /// Those of the Home tab, whose posts may drift by over a scene.
  let rows: () -> [TimelineRowModel]
  /// Back to the page above, which has no row for this one any more.
  let leave: () -> Void
  @State private var played: Played?
  @State private var plays = 0
  @State private var scene: ChillKind?

  private struct Played: Identifiable {
    let id = UUID()
    let plan: LaunchPlan
  }

  var body: some View {
    Form {
      Section {
        Text("Looks and plays, for the whole app. Reduce Motion and Low Power Mode win over all of it.")
          .font(.role(.detail))
          .foregroundStyle(.textSecondary)
          .listRowBackground(Color.clear)
      }
      startSection
      surprisesSection
      Section {
        SettingsLink(.farSideFound, "What was found", systemImage: "sparkles") {
          Text(FoundView.count(farSide.seen.count)).foregroundStyle(.textSecondary)
        }
        SettingsLink(.farSideStarts, "blazing fast™", systemImage: "stopwatch") {
          if let best = farSide.diary.best { Text(StartTimesView.words(best)).foregroundStyle(.textSecondary) }
        }
      }
      daySection
      ChillSection(farSide: farSide) { kind in OpenSheets.atOnce { scene = kind } }
      plainSection
      endSections
    }
    .navigationTitle("The far side of the moon")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { if !farSide.isKnown { farSide.isKnown = true } }
    .onChange(of: farSide.day) {
      // Its first start is the one it is known for.
      plays = 0
      PlanetPick.shared.prepare()
    }
    .onChange(of: farSide.often) { PlanetPick.shared.prepare() }
    .fullScreenCover(item: $played) { played in
      PlayedStart(plan: played.plan) { OpenSheets.atOnce { self.played = nil } }
    }
    .fullScreenCover(item: $scene) { kind in
      ChillView(kind, posts: ChillPosts(rows: rows), farSide: farSide) { OpenSheets.atOnce { scene = nil } }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
    // A tap on the status bar ends a scene and moves no list under it.
    .background { CoveredLists(areCovered: scene != nil) }
    .makesWay { (played, scene) = (nil, nil) }
  }

  // MARK: - The start

  private var startSection: some View {
    Section {
      VStack(alignment: .leading, spacing: 4) {
        LabeledContent("How long it stands") {
          Text(stands).accessibilityHidden(true)
        }
        Slider(
          value: Binding(get: { farSide.start.stands }, set: { farSide.start.stands = ($0 * 10).rounded() / 10 }),
          in: 0...LaunchTimes.longest, step: 0.1
        ) {
          Text("How long it stands")
        }
        .accessibilityValue(Text(stands))
        .accessibilityIdentifier("farSide.stands")
      }
      Picker("Which one", selection: $farSide.start.show) {
        Text("By chance").tag(LaunchShow?.none)
        Section("Every day") { shows(LaunchStart.allCases.map(LaunchShow.start)) }
        Section("Now and then") { shows(LaunchJoke.allCases.map(LaunchShow.joke)) }
      }
      .accessibilityIdentifier("farSide.show")
      Picker("How it gives way", selection: $farSide.start.opening) {
        Text("By chance").tag(LaunchOpening?.none)
        ForEach(LaunchOpening.allCases, id: \.self) { opening in
          if let title = AppSurprise(opening)?.title { Text(title).tag(LaunchOpening?.some(opening)) }
        }
      }
      .accessibilityIdentifier("farSide.opening")
      Button("Play it now", action: play)
        .disabled(farSide.start.stands == 0)
        .accessibilityIdentifier("farSide.play")
    } header: {
      Text("Start")
    } note: {
      Text("At 0 seconds there is no start screen. The ones that come now and then have a way out of their own.")
    }
  }

  private func shows(_ shows: [LaunchShow]) -> some View {
    ForEach(shows, id: \.self) { show in
      if let title = AppSurprise(show)?.title { Text(title).tag(LaunchShow?.some(show)) }
    }
  }

  private var stands: String {
    let seconds = farSide.start.stands.formatted(.number.precision(.fractionLength(1)))
    return String(localized: "\(seconds) s", comment: "A number of seconds, as 0.8 s")
  }

  private func play() {
    var dice = SystemRandomNumberGenerator()
    let plan = farSide.played(plays, for: account.hex, isStill: Stillness.isOn, using: &dice)
    plays += 1
    guard let plan else { return }
    OpenSheets.atOnce { played = Played(plan: plan) }
  }

  // MARK: - The surprises

  private var surprisesSection: some View {
    Section {
      Picker("How often", selection: $farSide.often) {
        ForEach(HowOften.allCases, id: \.self) { Text($0.title) }
      }
      .accessibilityIdentifier("farSide.often")
      ForEach(SurprisePlace.allCases, id: \.self) { place in
        SettingsLink(.farSideLook(place), place.title, systemImage: place.symbol) {
          Text(place.name(of: farSide.looks[place])).foregroundStyle(.textSecondary)
        }
      }
    } header: {
      Text("Small surprises")
    } note: {
      Text("How often counts for the jokes of the start too. What is chosen for a place always comes there.")
    }
  }

  // MARK: - Another day

  private var daySection: some View {
    Section {
      Picker("The day", selection: $farSide.day) {
        Text("Today").tag(FarSideDay?.none)
        ForEach(FarSideDay.allCases, id: \.self) { Text($0.title).tag(FarSideDay?.some($0)) }
      }
      .accessibilityIdentifier("farSide.day")
    } header: {
      Text("Another day")
    } note: {
      Text(
        """
        "Play it now" and the planet that turns while something loads go with this day, until the app is started anew.
        """)
    }
  }

  // MARK: - Nothing but text

  private var plainSection: some View {
    Section {
      Toggle("Nothing but text", isOn: $farSide.isPlain).accessibilityIdentifier("farSide.plain")
    } note: {
      Text(
        """
        Home as plain words: who wrote a post and when on one line, and the text. A picture, a video or a quoted post is \
        a line that opens it.
        """)
    }
  }

  // MARK: - The end

  @ViewBuilder private var endSections: some View {
    Section {
      Button("As it was") {
        farSide.putBack()
        PlanetPick.shared.prepare()
      }
      .disabled(farSide.isAsItWas)
      .accessibilityIdentifier("farSide.putBack")
    } note: {
      Text("Takes back every choice on this page. What was found and how fast the app was stay.")
    }
    Section {
      Button("Hide again") {
        farSide.isKnown = false
        leave()
      }
      .accessibilityIdentifier("farSide.hide")
    } note: {
      Text("Takes its row out of \"About Astrenza\". What was chosen stays.")
    }
  }
}

extension HowOften {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .never:
      LocalizedStringResource("howOften.never", defaultValue: "Never", comment: "How often small surprises come")
    case .seldom: "Seldom"
    case .asMeant: "As meant"
    case .often: "Often"
    case .always: "Always"
    }
  }
}

extension FarSideDay {
  fileprivate var title: LocalizedStringResource {
    switch self {
    case .newYear: "New Year’s Day"
    case .fullMoon: "Full moon"
    case .night: "Deep in the night"
    }
  }
}
