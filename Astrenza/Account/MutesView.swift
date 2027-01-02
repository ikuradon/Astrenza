import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// The settings' "Mutes and spam": how strongly spam folds, what this device mutes, to remove and to add to, and the
/// account's list from other apps, to read only. People are muted from a post's menu or their profile.
struct MutesView: View {
  let writer: AccountWriter
  let folding: SettingsModel
  /// The names of the people in the lists whose profile is stored.
  @State private var names: [PublicKey: String] = [:]
  /// What is still stored of the hidden posts.
  @State private var hidden: [PostName: HiddenPost] = [:]
  @State private var editMode = EditMode.inactive

  private var mutes: MuteModel { writer.mutes }
  private var people: Set<PublicKey> {
    Set((mutes.items + mutes.publicItems + mutes.privateItems).compactMap(\.person))
  }

  var body: some View {
    let own = mutes.ownItems
    Form {
      // First, since the lists below it grow.
      FoldingSection(model: folding)
      Section {
        ForEach(own, id: \.muted) { MuteRow(item: $0, mutes: mutes, names: names) }
          .onDelete { for item in $0.map({ own[$0] }) { writer.lift(item, named: item.shownValue(names)) } }
      } header: {
        EditableHeader(title: Text("Muted on this device"), editMode: $editMode, canEdit: !own.isEmpty)
      } note: {
        Text(
          """
          Mute people from the menu of a post or on their profile. Posts leave your lists, or come back, at the \
          next refresh. How long a mute lasts and whether it is paused stays on this device.
          """)
      }
      NewMuteSection(mutes: mutes)
      HiddenPostsSection(mutes: mutes, posts: hidden)
      listed
    }
    .editsLists($editMode, isEmpty: own.isEmpty)
    .navigationTitle("Mutes and spam")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: people) { names = await writer.names(of: people) }
    .task(id: mutes.hiddenPosts) { hidden = await writer.hiddenPosts(mutes.hiddenPosts) }
  }

  /// Why the private part is not in the list; nil when it is, or there is none. The key reads it at once, a signer may
  /// take as long as its user does.
  private var unreadPart: LocalizedStringKey? {
    if writer.signing == .remote, mutes.isReadingPrivatePart {
      return "This list has a private part. Your signer was asked to decrypt it."
    }
    guard mutes.isPrivatePartUnread else { return nil }
    return switch writer.signing {
    case .key: "The private part of this list could not be read."
    case .remote:
      "The private part of this list was not read: your signer has not decrypted it. Pull down in Home to ask it again."
    case nil: "This list has a private part. Reading it needs the account's private key or a signer."
    }
  }

  private var listed: some View {
    Section {
      if mutes.publicItems.isEmpty, mutes.privateItems.isEmpty, unreadPart == nil {
        EmptyLine(Text("No mutes yet"))
      }
      ForEach(mutes.publicItems, id: \.self) { MuteRow(item: $0, mutes: mutes, names: names) }
      ForEach(mutes.privateItems, id: \.self) { MuteRow(item: $0, mutes: mutes, names: names, isPrivate: true) }
      if let unreadPart {
        Label(unreadPart, systemImage: "lock")
          .foregroundStyle(.textSecondary)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("mutes.privateUnread")
      }
    } header: {
      Text("From your Nostr mute list")
    } note: {
      Text(
        "Written by your other apps. Astrenza applies this list and never changes it. A pause counts on this device only."
      )
    }
  }
}

/// One muted person, word, hashtag, pattern or conversation, when it ends, and the button to pause it.
private struct MuteRow: View {
  let item: MuteItem
  let mutes: MuteModel
  let names: [PublicKey: String]
  var isPrivate = false

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: item.shownValue(names)).lineLimit(1).foregroundStyle(isPaused ? .textSecondary : Color.primary)
        Text(verbatim: detail).font(.role(.detail)).foregroundStyle(.textSecondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("mutes.item")
      if isPrivate { Image(systemName: "lock.fill").foregroundStyle(.textSecondary).accessibilityLabel("Private") }
      Button(isPaused ? "Mute again" : "Pause", systemImage: isPaused ? "play.circle" : "pause.circle") {
        if isPaused { mutes.resume(item) } else { mutes.pause(item) }
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.quiet)
      .frame(minWidth: Tap.usual.side, minHeight: Tap.chip.side)
      .accessibilityIdentifier("mutes.pause")
    }
  }

  private var isPaused: Bool { mutes.isPaused(item) }

  private var detail: String {
    let kind = isPaused ? String(localized: "\(item.kind.title), paused") : item.kind.title
    guard let until = item.until else { return kind }
    let end = Date(timeIntervalSince1970: TimeInterval(until)).formatted(date: .abbreviated, time: .shortened)
    return String(localized: "\(kind), until \(end)")
  }
}

/// A word, a hashtag or a pattern to mute, and for how long.
private struct NewMuteSection: View {
  let mutes: MuteModel
  @State private var kind = MuteItem.Kind.word
  @State private var entry = ""
  @State private var length = MuteLength.forGood
  @State private var refusal: MuteRefusal?

  var body: some View {
    Section("Add") {
      Picker("Kind", selection: $kind) {
        ForEach([MuteItem.Kind.word, .hashtag, .regex], id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      KeylessField(text: $entry) {
        TextField(kind.example, text: $entry)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.done)
          .onSubmit(add)
          .holdsWriting(!entry.isEmpty)
          .accessibilityLabel(kind.title)
          .accessibilityIdentifier("mutes.entry")
      }
      if let refusal {
        ProblemLine(refusal.message, kind: .refused)
          .accessibilityIdentifier("mutes.refusal")
      }
      Picker("How long", selection: $length) {
        ForEach(MuteLength.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Button("Mute", action: add)
        .disabled(entry.isEmpty)
        .accessibilityIdentifier("mutes.add")
    }
    .onChange(of: entry) { _, new in if !new.isEmpty { refusal = nil } }
    .onChange(of: kind) { refusal = nil }
  }

  private func add() {
    do throws(MuteRefusal) {
      if try mutes.mute(kind, entry, for: length) { entry = "" }
      refusal = nil
    } catch {
      refusal = error
    }
  }
}

extension MuteItem {
  /// What it mutes: the same row while it is paused.
  fileprivate var muted: MuteItem { MuteItem(kind: kind, value: value) }
  fileprivate var person: PublicKey? { kind == .person ? PublicKey(hex: value) : nil }

  /// What is muted, on one line.
  fileprivate func shownValue(_ names: [PublicKey: String]) -> String {
    switch kind {
    case .person: person.map { names[$0] ?? HomeKeyLabel.short($0) } ?? ""
    case .conversation, .post: EventID(hex: value).map(HomeKeyLabel.short) ?? ""
    case .hashtag: NotSentSection.line("#\(value)")
    case .word, .regex: NotSentSection.line(value)
    }
  }
}

extension MuteItem.Kind {
  fileprivate var title: String {
    switch self {
    case .person: String(localized: "Person")
    case .word: String(localized: "Word")
    case .hashtag: String(localized: "Hashtag")
    case .regex: String(localized: "Pattern")
    case .conversation: String(localized: "Conversation")
    case .post: String(localized: "Post")
    }
  }

  fileprivate var example: String {
    switch self {
    case .hashtag: String(localized: "#hashtag")
    case .regex: String(localized: "Regular expression")
    case .person, .word, .conversation, .post: String(localized: "A word or several")
    }
  }
}

extension MuteRefusal {
  fileprivate var message: String {
    switch self {
    case .empty: String(localized: "There is nothing to mute.")
    case .hashtagWithSpaces: String(localized: "A hashtag has no spaces.")
    case .invalidPattern: String(localized: "This is not a valid regular expression.")
    case .matchesEverything: String(localized: "This pattern would mute every post.")
    }
  }
}

extension AccountWriter {
  /// The names of those who have one here: of their stored profile, or from the user. Each on one line.
  func names(of people: Set<PublicKey>) async -> [PublicKey: String] {
    guard !people.isEmpty else { return [:] }
    let profiles = await read { store in try store.events(matching: Filter(authors: Array(people), kinds: [0])) }
    var names: [PublicKey: String] = [:]
    // The newest first: the oldest is overwritten.
    for event in (profiles ?? []).reversed() {
      names[event.pubkey] = ProfileMetadata(event: event).flatMap { HomeProfile($0).name }.map(NotSentSection.line)
    }
    for person in people { petnames.names[person].map { names[person] = $0 } }
    return names
  }
}
