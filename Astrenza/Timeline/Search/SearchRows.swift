import AstrenzaDesign
import HomeTimeline
import NostrKit
import RelayCore
import SwiftUI
import SyncCore
import TimelineSources

/// What stands between the lists of a search.
struct SearchHeader: View {
  let title: LocalizedStringKey

  init(_ title: LocalizedStringKey) { self.title = title }

  var body: some View {
    Text(title)
      .font(.role(.control))
      .foregroundStyle(.textSecondary)
      .padding(.horizontal, 16)
      .padding(.top, 20)
      .padding(.bottom, 4)
      .accessibilityAddTraits(.isHeader)
  }
}

struct SearchNotice: View {
  let text: String
  /// Something went wrong, or what was typed is not taken.
  let problem: ProblemLine.Kind?

  init(_ text: String, problem: ProblemLine.Kind? = nil) { (self.text, self.problem) = (text, problem) }

  var body: some View {
    Group {
      if let problem {
        ProblemLine(text, kind: problem)
      } else {
        Text(verbatim: text).font(.role(.noticeText)).foregroundStyle(.textSecondary)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .accessibilityElement(children: .combine)
  }
}

/// What the text names by itself: a tap opens it, as the keyboard's search key does.
struct SearchOpenRow: View {
  /// Not a key, whose Markdown would make a link of an address, with a tap of its own.
  let title: String
  var detail: String?
  let symbol: String
  var isRunning = false
  let open: () -> Void

  init(
    _ title: String.LocalizationValue, detail: String? = nil, symbol: String, isRunning: Bool = false,
    open: @escaping () -> Void
  ) {
    (self.title, self.detail, self.symbol) = (String(localized: title), detail, symbol)
    (self.isRunning, self.open) = (isRunning, open)
  }

  var body: some View {
    VStack(spacing: 0) {
      row
      Divider()
    }
  }

  private var row: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        Image(systemName: symbol).imageScale(.large).foregroundStyle(.tint).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title)
          if let detail { Text(verbatim: detail).font(.role(.rowText)).foregroundStyle(.textSecondary) }
        }
        .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if isRunning {
          ProgressView()
        } else {
          Image(systemName: "chevron.forward").imageScale(.small).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
      }
      .padding(16)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("search.open")
  }
}

struct SearchMoreRow: View {
  let title: LocalizedStringKey
  let show: () -> Void

  init(_ title: LocalizedStringKey, show: @escaping () -> Void) { (self.title, self.show) = (title, show) }

  var body: some View {
    Button(action: show) {
      Text(title)
        .foregroundStyle(.tint)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.horizontal, 16)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

/// Somebody found: the address is what their profile says, so it has no mark here; "Following" tells the one the
/// account follows from another who took the same name.
struct SearchPersonRow: View {
  let person: SearchPerson
  let picturesReady: Int
  let open: () -> Void
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        HomeAvatarCircle(author: person.id, profile: person.profile, picturesReady: picturesReady, size: size)
        VStack(alignment: .leading, spacing: 2) {
          HomePersonLines(
            person: person.id, profile: person.profile, picturesReady: picturesReady, verdict: nil)
          if person.isFollowed { Text("Following").font(.role(.note)).foregroundStyle(.textSecondary) }
        }
        .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("search.person")
  }
}

/// Asking relays for the words: who gets them, the button, and what came of it. Without a relay that searches, the
/// place to enter one.
struct SearchRelaySection: View {
  @Bindable var model: SearchModel
  let timelines: TimelinesModel
  /// Opens the form of a timeline with the search in it.
  let keep: (FilterDraft) -> Void

  var body: some View {
    SearchHeader("On relays")
    switch model.asking {
    case .notAsked:
      if !model.isAskable {
        SearchNotice(String(localized: "This could be a key, so no relay is asked for it."))
      } else if let relays = model.relays {
        askButton("Search on relays")
        SearchNotice(Self.destination(relays)).accessibilityIdentifier("search.destination")
        if relays.source == .device {
          SearchMoreRow("Forget this relay") { Task { await model.forgetRelay() } }
            .accessibilityIdentifier("search.forgetRelay")
        }
      } else if model.list?.scope.seenOn.isEmpty == false {
        SearchNotice(String(localized: "None of this timeline's relays is known to search."))
          .accessibilityIdentifier("search.noRelay")
      } else {
        SearchRelayEntry(model: model)
      }
    case .running(let relays):
      let share = LoadingShare(model.pulls.first.answers)
      HStack(spacing: 8) {
        LoadingPlanet(size: .small, share: share).accessibilityHidden(true)
        Text("Asking \(Self.hosts(relays))…").foregroundStyle(.textSecondary)
      }
      .font(.role(.rowText))
      .padding(16)
      .accessibilityElement(children: .combine)
      .accessibilityValue(share)
    case .ended(let relays, let unanswered):
      SearchNotice(Self.result(relays, unanswered: unanswered, isEmpty: model.source.found.isEmpty))
        .accessibilityIdentifier("search.answered")
      if unanswered {
        askButton(
          LocalizedStringResource(
            "search.askAgain", defaultValue: "Ask again", comment: "Sends the same search to the relays once more"))
      }
      if let kept = model.kept { keepButton(kept) }
    }
  }

  private func askButton(_ title: LocalizedStringResource) -> some View {
    button(title, symbol: "antenna.radiowaves.left.and.right") { model.askRelays() }
      .disabled(!model.isReady)
      .accessibilityIdentifier("search.askRelays")
  }

  private func keepButton(_ search: FilterDraft) -> some View {
    let isTimeline = search.filter.map { timelines.shows(.filter($0)) } ?? false
    return button(
      isTimeline ? "This is in timelines" : "Keep as a timeline", symbol: "rectangle.stack.badge.plus"
    ) { keep(search) }
    .disabled(isTimeline)
    .accessibilityIdentifier("search.keep")
  }

  private func button(
    _ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      // Not a `Label`: a list gives its symbol a column of its own, and a large text breaks inside a word beside it.
      HStack(spacing: 8) {
        Image(systemName: symbol).accessibilityHidden(true)
        Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      }
    }
    .buttonStyle(.quiet(.capsule))
    .padding(.horizontal, 16)
    .padding(.vertical, 6)
  }

  private static func hosts(_ relays: SearchRelays) -> String {
    ListFormatter.localizedString(byJoining: relays.relays.map(\.shownHost))
  }

  static func destination(_ relays: SearchRelays) -> String {
    let hosts = hosts(relays)
    return switch relays.source {
    case .list: String(localized: "Your words go to \(hosts), from your account's search relays.")
    case .device: String(localized: "Your words go to \(hosts), the relay you entered.")
    case .readRelays: String(localized: "Your words go to \(hosts), among the relays you read from.")
    case .person: String(localized: "Your words go to \(hosts), among the relays this person writes to.")
    case .timeline: String(localized: "Your words go to \(hosts), among this timeline's relays.")
    }
  }

  private static func result(_ relays: SearchRelays, unanswered: Bool, isEmpty: Bool) -> String {
    let hosts = hosts(relays)
    return switch (isEmpty, unanswered) {
    case (false, false): String(localized: "Found on \(hosts):")
    case (false, true): String(localized: "Found on \(hosts). Not every relay answered in full.")
    case (true, false): String(localized: "Nothing more was found on \(hosts).")
    case (true, true): String(localized: "Nothing more was found. Not every relay answered: \(hosts).")
    }
  }
}

private struct SearchRelayEntry: View {
  @Bindable var model: SearchModel
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    SearchNotice(
      String(
        localized: """
          None of your relays is known to search. Enter one that does: it gets the words you search for, once you tap \
          "Search on relays". Astrenza has none of its own.
          """)
    )
    .accessibilityIdentifier("search.noRelay")
    if let refusal = model.relayRefusal {
      SearchNotice(refusal, problem: .refused)
        .accessibilityIdentifier("search.relayRefusal")
    }
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    layout {
      TextField("wss://relay.example.com", text: $model.newRelay)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .submitLabel(.done)
        .onSubmit { add() }
        .accessibilityLabel("Relay for searches")
        .accessibilityIdentifier("search.newRelay")
        // As the search field: it ends with a private key typed in it.
        .id(model.keysTaken)
      Button("Add", action: add)
        .buttonStyle(.quiet)
        .disabled(model.newRelay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("search.addRelay")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 6)
  }

  private func add() { Task { await model.addRelay() } }
}
