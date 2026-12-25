import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import UIKit
import ZapCore

/// What a long press on a post offers (docs/spec.md, W10): the actions of the buttons under it, and what has no button.
/// The timelines and a post's detail show it as a menu of UIKit's, the lists SwiftUI draws (`ListedPost`) as one of
/// SwiftUI's (`PostMenuButtons`).
@MainActor
struct PostMenuItem {
  let title: String
  let symbol: String
  var isDestructive = false
  let perform: @MainActor () -> Void

  /// The groups of the menu, in order. `post` is the one the row draws: a repost's is the post it reposts.
  static func groups(for post: HomePost, writer: AccountWriter) -> [[PostMenuItem]] {
    let id = post.id
    let isReacted = writer.activity.isReacted(id)
    let isReposted = writer.activity.isReposted(id)
    let write = [
      PostMenuItem(title: String(localized: "Reply"), symbol: "bubble.left") { writer.compose(at: .reply(to: id)) },
      PostMenuItem(
        title: isReposted ? String(localized: "Undo repost") : String(localized: "Repost"),
        symbol: "arrow.2.squarepath"
      ) { Task { if isReposted { await writer.undoRepost(of: id) } else { await writer.repost(id) } } },
      PostMenuItem(title: String(localized: "Quote"), symbol: "quote.bubble") {
        writer.compose(at: .quote(of: id))
      },
      PostMenuItem(
        title: isReacted ? String(localized: "Take reaction back") : String(localized: "React"),
        symbol: isReacted ? "heart.slash" : "heart"
      ) { Task { await writer.toggleReaction(to: id) } },
    ]
    let take = [
      PostMenuItem(title: String(localized: "Copy text"), symbol: "doc.on.doc") {
        Task { if let text = await writer.text(about: id) { UIPasteboard.general.string = text } }
      },
      PostMenuItem(title: String(localized: "Copy address"), symbol: "link") {
        Task { UIPasteboard.general.string = await writer.address(of: id, by: post.author) }
      },
      PostMenuItem(title: String(localized: "Share"), symbol: "square.and.arrow.up") {
        Task { await writer.share(id, by: post.author) }
      },
    ]
    guard post.author == writer.account else {
      let name = NotSentSection.line(post.profile?.name ?? HomeKeyLabel.short(post.author))
      let isMuted = writer.mutes.isMuted(post.author)
      let mute = PostMenuItem(
        title: isMuted ? String(localized: "Unmute @\(name)") : String(localized: "Mute @\(name)"),
        symbol: isMuted ? "speaker.wave.2" : "speaker.slash"
      ) { writer.mutes.tapped(post.author, name: name) }
      let zap = PostMenuItem(title: String(localized: "Zap"), symbol: "bolt") { writer.zap(post.author, for: id) }
      return [write + (ZapFeature.isOn ? [zap] : []), take, [mute]]
    }
    let delete = PostMenuItem(title: String(localized: "Delete post"), symbol: "trash", isDestructive: true) {
      writer.deleting = id
    }
    return [write, take, [delete]]
  }
}

struct PostMenuButtons: View {
  let post: HomePost
  let writer: AccountWriter?

  var body: some View {
    if let writer, let post = post.drawn {
      ForEach(Array(PostMenuItem.groups(for: post, writer: writer).enumerated()), id: \.offset) { _, group in
        Section {
          ForEach(group, id: \.title) { item in
            Button(item.title, systemImage: item.symbol, role: item.isDestructive ? .destructive : nil) {
              item.perform()
            }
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
}
