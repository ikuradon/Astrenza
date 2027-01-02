import AstrenzaDesign
import HomeTimeline
import NostrKit
import RelayCore
import Resolvers
import SwiftUI

/// A set as the page with all of them shows it: its name, who made it, its first emoji, and what is to be said of it.
struct EmojiSetRow: View {
  let set: EmojiLists.Named
  let emoji: AccountEmoji
  let people: MessagePeople
  let pictures: AccountPictures

  var body: some View {
    let maker = people.shownName(of: set.address.pubkey)
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: Self.title(set.kept?.title ?? EmojiSet.title(of: set.address)))
      Group {
        if let kept = set.kept, !kept.first.isEmpty {
          Text("By \(maker), \(kept.count) emoji")
        } else {
          Text("By \(maker)")
        }
      }
      .font(.role(.detail))
      .foregroundStyle(.textSecondary)
      if let first = set.kept?.first, !first.isEmpty { FirstEmoji(emoji: first, pictures: pictures) }
      if let remark = emoji.remark(on: set) {
        Text(verbatim: remark)
          .font(.role(.detail))
          .foregroundStyle(.textSecondary)
          .accessibilityIdentifier("emoji.set.remark")
      }
    }
    .accessibilityElement(children: .combine)
    // Named in a text: who made a set is no reason to load their picture.
    .task(id: set.address.pubkey) { people.show([set.address.pubkey], onlyNames: true) }
  }

  static func title(_ title: String?) -> String { title ?? String(localized: "Set without a name") }
}

/// As many emoji as fit beside each other, to know a set by.
struct FirstEmoji: View {
  let emoji: [ReactionEmoji]
  let pictures: AccountPictures
  @Environment(\.dynamicTypeSize) private var textSize

  var body: some View {
    // While pictures wait for a tap their names stand there.
    let most = ResolverDisplay.shared.picturesWait ? 3 : textSize.isAccessibilitySize ? 4 : 8
    HStack(spacing: 8) {
      ForEach(emoji.prefix(most)) { EmojiPicture(emoji: $0, pictures: pictures, isLarge: false) }
    }
    .lineLimit(1)
    .accessibilityHidden(true)
  }
}

/// A custom emoji on the pages about them, which loads its picture itself: no list's resolvers do it there.
struct EmojiPicture: View {
  let emoji: ReactionEmoji
  let pictures: AccountPictures
  var isLarge = true
  @Environment(\.pictureRoute) private var route

  var body: some View {
    ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: isLarge)
      .task(id: emoji.id) {
        guard let custom = emoji.custom else { return }
        pictures.load([custom], by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
      }
  }
}

extension AccountEmoji {
  /// What is to be said of a set besides its emoji or instead of them; nil: it is here, and all of it is offered.
  func remark(on set: EmojiLists.Named) -> String? {
    guard set.isRead else {
      return String(localized: "Not offered: only the first \(EmojiLists.maximumSets) sets are.")
    }
    guard let kept = set.kept else {
      return remark(onMissing: set.address, isDeleted: !missing.contains(set.address))
    }
    if kept.first.isEmpty { return EmojiSetView.hasNone }
    if kept.offered == 0 {
      return String(
        localized:
          "Not offered: the sets before it have \(EmojiLists.maximumEmoji) emoji together, the most there can be.")
    }
    if kept.offered < kept.count {
      return String(
        localized: """
          Only its first \(kept.offered) are offered: with the sets before it that is \(EmojiLists.maximumEmoji), the \
          most there can be.
          """)
    }
    return nil
  }

  /// Why a set shows no emoji, and where it was looked for.
  func remark(onMissing set: EventCoordinate, isDeleted: Bool) -> String {
    if isDeleted { return String(localized: "Its maker deleted this set.") }
    if asking.contains(set) { return String(localized: "Looking for this set…") }
    guard let look = looks[set], look.answeredAt != nil else { return String(localized: "No relay answered.") }
    let relays = Self.hosts(look.relays)
    switch (relays, look.wasWithOthers) {
    case (let relays?, false): return String(localized: "Not found on \(relays).")
    case (let relays?, true):
      return String(localized: "Not found. Looked for on the relays of its maker and on \(relays).")
    case (nil, _): return String(localized: "Not found on any relay that was asked.")
    }
  }

  /// The first three, and how many more.
  private static func hosts(_ relays: Set<RelayURL>) -> String? {
    guard !relays.isEmpty else { return nil }
    var named = Set(relays.map(\.shownHost)).sorted()
    if named.count > 4 { named = named.prefix(3) + [String(localized: "\(named.count - 3) more")] }
    return named.formatted(.list(type: .and))
  }
}

extension View {
  /// Why a change was not written, over the bottom of the screen.
  func saysWhatEmojiNeed(_ model: EmojiListModel) -> some View {
    saysProblem(model.problem, as: "emoji.problem")
      .onAppear { model.opened() }
      .onDisappear { model.closed() }
  }
}
