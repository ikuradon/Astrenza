import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import UIKit
import ZapCore

/// One entry of a post's menus. The timelines and a post's detail show them as a menu of UIKit's, the lists SwiftUI draws
/// (`ListedPost`) as one of SwiftUI's (`PostMenuButtons`).
struct PostMenuItem {
  let title: String
  let symbol: String
  var isDestructive = false
  /// It opens these instead of doing something.
  var children: [PostMenuItem] = []
  var perform: @MainActor () -> Void = {}

  /// The groups as UIKit shows them, a line between two.
  @MainActor static func menu(_ groups: [[PostMenuItem]]) -> UIMenu {
    UIMenu(
      children: groups.map { group in
        UIMenu(options: .displayInline, children: group.map(\.element))
      })
  }

  @MainActor private var element: UIMenuElement {
    let image = UIImage(systemName: symbol)
    guard children.isEmpty else { return UIMenu(title: title, image: image, children: children.map(\.element)) }
    return UIAction(title: title, image: image, attributes: isDestructive ? .destructive : []) { _ in perform() }
  }
}

/// What a post's menus offer (docs/spec.md, W10), in groups: the menu button's, a long press on one of the buttons, and
/// a long press on the post, which has it all. The same for everybody's posts, but for zapping, muting and deleting.
@MainActor
struct PostMenu {
  /// The one the row draws: a repost's is the post it reposts.
  let post: HomePost
  /// The event of the row, when that is another one: the repost.
  var row: EventID?
  let writer: AccountWriter
  /// Opens the post's detail; nil where that is open.
  let open: (@MainActor (EventID) -> Void)?
  /// What the list the row is in does itself.
  var perform: @MainActor (TimelineRowAction) -> Void = { _ in }

  private var id: EventID { post.id }
  private var isOwn: Bool { post.author == writer.account }

  /// The menu button's. What stands on a button of its own is not in it.
  var more: [[PostMenuItem]] {
    filled([
      [hide], [relays], [translate], [copyAddress, browser], PostList.allCases.map(view) + [details],
      isOwn ? [pin, delete] : [mute], [event],
    ])
  }

  /// A long press on the post.
  var whole: [[PostMenuItem]] {
    filled([
      [reply, repost, quote, react, chooseEmoji, zap], links, [hide], [relays],
      [translate, copyText, copyAddress, share, browser], PostList.allCases.map(view),
      isOwn ? [pin, delete] : [mute], [event],
    ])
  }

  /// A long press on a button; nil where that button is missing or has nothing of its own to offer.
  func groups(at place: PostBarPlace) -> [[PostMenuItem]]? {
    let groups = entries(at: place)
    return groups.isEmpty ? nil : groups
  }

  private func entries(at place: PostBarPlace) -> [[PostMenuItem]] {
    switch place {
    case .reply:
      filled([
        post.kind == 1
          ? others {
            String(localized: "Reply from \($0)")
          } does: {
            .reply(to: $0)
          } : [], [conversation],
      ])
    case .repost:
      filled([
        [view(.quotes), view(.reposts)],
        others {
          String(localized: "Repost from \($0)")
        } does: {
          .repost($0)
        }, [quote, repost],
      ])
    case .react:
      filled([
        [view(.reactions)],
        others {
          String(localized: "React from \($0)")
        } does: {
          .react(to: $0)
        }, [react, chooseEmoji],
      ])
    case .zap: zap == nil ? [] : filled([[view(.zaps)], ZapModel.amounts.map(zapping)])
    case .share: filled([[copyAddress, copyText, browser]])
    case .more: more
    }
  }

  private func filled(_ groups: [[PostMenuItem?]]) -> [[PostMenuItem]] {
    groups.map { $0.compactMap(\.self) }.filter { !$0.isEmpty }
  }

  // MARK: What the buttons do

  private var reply: PostMenuItem {
    PostMenuItem(title: String(localized: "Reply"), symbol: "bubble.left") { writer.answer(post) }
  }

  private var repost: PostMenuItem {
    let isReposted = writer.activity.isReposted(id)
    return PostMenuItem(
      title: isReposted ? String(localized: "Undo repost") : String(localized: "Repost"), symbol: "arrow.2.squarepath"
    ) { Task { if isReposted { await writer.undoRepost(of: id) } else { await writer.repost(id) } } }
  }

  private var quote: PostMenuItem {
    PostMenuItem(title: String(localized: "Quote"), symbol: "quote.bubble") { writer.compose(at: .quote(of: id)) }
  }

  private var react: PostMenuItem {
    let isReacted = writer.activity.isReacted(id)
    return PostMenuItem(
      title: isReacted ? String(localized: "Take reaction back") : String(localized: "React"),
      symbol: isReacted ? "heart.slash" : "heart"
    ) { Task { await writer.toggleReaction(to: id) } }
  }

  /// The sheet marks those the account reacted with.
  private var chooseEmoji: PostMenuItem {
    PostMenuItem(title: String(localized: "Choose an emoji"), symbol: "face.smiling") { writer.chooseEmoji(for: id) }
  }

  private var zap: PostMenuItem? {
    guard ZapFeature.isOn, !isOwn, post.profile?.takesZaps == true else { return nil }
    return PostMenuItem(title: String(localized: "Zap"), symbol: "bolt") { writer.zap(post.author, for: id) }
  }

  /// Opens the zap sheet with this amount: a comment is written there, and nothing is paid before its button.
  private func zapping(with satoshis: Int64) -> PostMenuItem {
    PostMenuItem(title: ZapText.sats(satoshis), symbol: "bolt") { writer.zap(post.author, for: id, satoshis: satoshis) }
  }

  private var share: PostMenuItem {
    PostMenuItem(title: String(localized: "Share"), symbol: "square.and.arrow.up") {
      Task { await writer.share(post) }
    }
  }

  // MARK: What has no button

  /// With how many took it, when that is known.
  private var relays: PostMenuItem {
    let title =
      writer.deliveries.posts[id].map { String(localized: "Relays, \($0.taken) of \($0.relays.count)") }
      ?? String(localized: "Relays")
    return PostMenuItem(title: title, symbol: "antenna.radiowaves.left.and.right") {
      writer.showingRelays = PostRelaysRequest(id: id)
    }
  }

  /// The account's other accounts on this device that can sign, one entry each.
  private func others(
    _ title: (String) -> String, does tap: @escaping (EventID) -> OtherAccountTap
  ) -> [PostMenuItem] {
    (writer.others?.signingAccounts(besides: writer.account) ?? []).map { other in
      PostMenuItem(title: title(other.title), symbol: "person.crop.circle") {
        writer.others?.carryOut(tap(id), as: other.account, for: writer)
      }
    }
  }

  private var conversation: PostMenuItem? {
    open.map { open in
      PostMenuItem(title: String(localized: "Open conversation"), symbol: "bubble.left.and.bubble.right") { open(id) }
    }
  }

  private var details: PostMenuItem? {
    open.map { open in
      PostMenuItem(title: String(localized: "View details"), symbol: "doc.text.magnifyingglass") { open(id) }
    }
  }

  /// A list of who did something with the post, or of what quotes it. None of one no relay has, and its zaps only when it
  /// can get any.
  private func view(_ list: PostList) -> PostMenuItem? {
    guard let open = writer.openList, writer.unsent[id] == nil else { return nil }
    if list == .zaps, !ZapFeature.isOn || post.profile?.takesZaps != true { return nil }
    let (title, symbol) =
      switch list {
      case .quotes: (String(localized: "View quotes"), "text.quote")
      case .reposts: (String(localized: "View reposts"), "person.2")
      case .reactions: (String(localized: "View reactions"), "heart.text.square")
      case .zaps: (String(localized: "View zaps"), "bolt.circle")
      }
    return PostMenuItem(title: title, symbol: symbol) { open(list, id) }
  }

  private var translate: PostMenuItem? {
    guard PostTranslation.isOffered(for: post) else { return nil }
    return PostMenuItem(title: String(localized: "Translate"), symbol: "translate") {
      writer.translating = PostTranslation.text(of: post)
    }
  }

  private var copyText: PostMenuItem {
    PostMenuItem(title: String(localized: "Copy text"), symbol: "doc.on.doc") {
      Task { if let text = await writer.text(about: id) { UIPasteboard.general.string = text } }
    }
  }

  private var copyAddress: PostMenuItem {
    PostMenuItem(title: String(localized: "Copy address"), symbol: "link") {
      Task { UIPasteboard.general.string = await writer.address(of: post) }
    }
  }

  private var browser: PostMenuItem {
    PostMenuItem(title: String(localized: "Open in browser"), symbol: "safari") {
      Task {
        guard let page = PostWebPage.url(for: await writer.address(of: post)) else { return }
        await UIApplication.shared.open(page)
      }
    }
  }

  /// None of a text that is covered: nobody saw them yet.
  private var links: [PostMenuItem] {
    post.isCovered || post.mute.isOneLine ? [] : PostMenuItem.links(TextLink.all(in: post.runs))
  }

  private var event: PostMenuItem? {
    PostMenuItem.showEvent { writer.showingEvent = .post(id, row: row ?? id, card: post.undrawn) }
  }

  /// The menu of a row in place of a post the app cannot draw, `undrawn`; nil without developer mode.
  static func event(_ undrawn: EventID, row: EventID, writer: AccountWriter) -> [[PostMenuItem]]? {
    PostMenuItem.showEvent { writer.showingEvent = .post(undrawn, row: row) }.map { [[$0]] }
  }

  /// The post alone, for this account on this device (docs/spec.md, "Mutes"); its own can be deleted. The row it was
  /// tapped on follows at once, everything else as after a mute.
  private var hide: PostMenuItem? {
    guard !isOwn else { return nil }
    let row = row ?? id
    guard writer.mutes.isHidden(id) else {
      return PostMenuItem(title: String(localized: "Hide post"), symbol: "eye.slash") {
        if writer.mutes.hide(id) { perform(.hide(id, row: row)) }
      }
    }
    return PostMenuItem(title: String(localized: "Show again"), symbol: "eye") {
      writer.mutes.showAgain(id)
      if post.mute.isOneLine { perform(.revealPost(row)) }
    }
  }

  private var mute: PostMenuItem {
    let name = NotSentSection.line(post.profile?.name ?? HomeKeyLabel.short(post.author))
    let isMuted = writer.mutes.isMuted(post.author)
    return PostMenuItem(
      title: isMuted ? String(localized: "Unmute @\(name)") : String(localized: "Mute @\(name)"),
      symbol: isMuted ? "speaker.wave.2" : "speaker.slash"
    ) { writer.mutes.tapped(post.author, name: name) }
  }

  /// On the account's profile, where its notes can stand: not one that no relay has yet.
  private var pin: PostMenuItem? {
    guard isOwn, post.kind == 1, writer.unsent[id] == nil else { return nil }
    let isPinned = writer.activity.pins.contains(id)
    return PostMenuItem(
      title: isPinned ? String(localized: "Unpin") : String(localized: "Pin to profile"),
      symbol: isPinned ? "pin.slash" : "pin"
    ) { Task { await writer.setPinned(id, !isPinned) } }
  }

  private var delete: PostMenuItem {
    PostMenuItem(title: String(localized: "Delete post"), symbol: "trash", isDestructive: true) { writer.deleting = id }
  }
}

// The swipes (`TimelineSwipe`).
extension PostMenu {
  /// Whether this post has it at all.
  func offers(_ action: SwipeAction) -> Bool { item(for: action) != nil }

  func perform(_ action: SwipeAction) {
    guard action == .repost else {
      item(for: action)?.perform()
      return
    }
    // A swipe is done sooner than meant: this one asks.
    if writer.canWrite { writer.reposting = id } else { writer.problem = .readOnly }
  }

  private func item(for action: SwipeAction) -> PostMenuItem? {
    switch action {
    case .reply: reply
    case .repost: repost
    case .quote: quote
    case .react: react
    case .emoji: chooseEmoji
    case .zap: zap
    case .share: share
    case .conversation: conversation
    case .translate: translate
    case .copyAddress: copyAddress
    }
  }
}

/// The page that shows a post to whoever has no Nostr app. The app itself asks it nothing: only a tap opens it, in the
/// browser.
enum PostWebPage {
  static func url(for address: String) -> URL? {
    URL(string: "https://njump.me/" + (address.hasPrefix("nostr:") ? String(address.dropFirst(6)) : address))
  }
}

/// A menu's entries where SwiftUI shows it: `place`'s, or without one those of the whole post.
struct PostMenuButtons: View {
  let menu: PostMenu?
  var place: PostBarPlace?

  init(_ menu: PostMenu?, at place: PostBarPlace? = nil) { (self.menu, self.place) = (menu, place) }

  init(post: HomePost, writer: AccountWriter?, actions: TimelineRowActions) {
    menu = writer.flatMap { writer in
      post.drawn.map {
        PostMenu(post: $0, row: post.id, writer: writer, open: actions.openNote, perform: actions.perform)
      }
    }
  }

  var body: some View {
    MenuItems { menu.map { menu in place.flatMap(menu.groups) ?? menu.whole } ?? [] }
  }
}

/// The groups of a menu as SwiftUI shows them. Asked for when the menu opens, not with every row.
struct MenuItems: View {
  let groups: () -> [[PostMenuItem]]

  init(_ groups: @escaping () -> [[PostMenuItem]]) { self.groups = groups }

  var body: some View {
    ForEach(Array(groups().enumerated()), id: \.offset) { _, group in Section { items(group) } }
  }

  /// By their place: two accounts may have one name.
  private func items(_ items: [PostMenuItem]) -> some View {
    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
      if item.children.isEmpty {
        Button(item.title, systemImage: item.symbol, role: item.isDestructive ? .destructive : nil) { item.perform() }
      } else {
        Menu(item.title, systemImage: item.symbol) {
          ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
            Button(child.title, systemImage: child.symbol) { child.perform() }
          }
        }
      }
    }
  }
}

extension HomePost {
  /// The post a row draws: its own, or the stored one a repost shows; nil while that is missing, and for what somebody
  /// did with a post of the account: nobody replies to a reaction.
  var drawn: HomePost? {
    switch body {
    case .repost(_, _, let post): post
    case .activity: nil
    case .text, .media: self
    }
  }

  /// The stored post its card names and cannot draw, for its kind.
  var undrawn: EventID? {
    guard let card, let note = card.note, !note.isSupported, !note.isDeleted else { return nil }
    return card.id
  }
}
