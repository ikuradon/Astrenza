import AstrenzaDesign
import HomeTimeline
import NostrKit
import StoreCore
import SwiftUI
import TimelineSources

/// The posts hidden one by one (docs/spec.md, "Mutes"), the last one first.
struct HiddenPostsSection: View {
  let mutes: MuteModel
  let posts: [PostName: HiddenPost]

  var body: some View {
    Section {
      ForEach(mutes.hiddenPosts, id: \.self) { post in
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: posts[post]?.text ?? HomeKeyLabel.short(post)).lineLimit(2)
            if let author = posts[post]?.author {
              Text(verbatim: author).font(.role(.detail)).foregroundStyle(.textSecondary).lineLimit(1)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("mutes.hidden")
          Button("Show again") { mutes.showAgain(post) }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("mutes.showAgain")
        }
      }
    } header: {
      Text("Hidden posts")
    } note: {
      Text("Hide a post from its menu. Only this device knows, and nobody is told.")
    }
  }
}

/// A hidden post as the settings name it, each on one line.
struct HiddenPost: Equatable {
  let author: String
  let text: String
}

extension AccountWriter {
  /// Those of the hidden posts that are still stored. One nobody would want to read unasked is named by its warning.
  func hiddenPosts(_ posts: [PostName]) async -> [PostName: HiddenPost] {
    guard !posts.isEmpty else { return [:] }
    let stored = await read { try $0.posts(named: posts.prefix(500)) } ?? []
    let names = await names(of: Set(stored.map(\.pubkey)))
    return Dictionary(
      stored.map { event in
        let text = HomePost(event: event)?.contentWarning == nil ? event.postText : String(localized: "Content warning")
        let author = names[event.pubkey] ?? HomeKeyLabel.short(event.pubkey)
        return (event.lastingName, HiddenPost(author: author, text: NotSentSection.line(text)))
      }, uniquingKeysWith: { first, _ in first })
  }
}
