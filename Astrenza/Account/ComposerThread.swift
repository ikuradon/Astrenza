import Compose
import SwiftUI

/// The post before or after the one being written, in one line: a tap goes on with that one. Nothing where there is none.
struct ComposerNeighbour: View {
  let model: ComposerModel
  let number: Int
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize

  var body: some View {
    if model.thread.posts.indices.contains(number) {
      Button {
        model.show(number)
      } label: {
        HStack(spacing: 10) {
          Text(number + 1, format: .number)
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .background(Color.gray.opacity(0.15), in: .circle)
            .frame(width: avatar)
          line(of: model.thread.posts[number])
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(!model.canShow(number))
      // Two of them and the largest text would leave no room to write.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Post \(number + 1) of \(model.thread.posts.count)"))
      .accessibilityValue(line(of: model.thread.posts[number]))
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier(number < model.index ? "composer.previousPost" : "composer.nextPost")
    }
  }

  private func line(of post: PostDraft) -> Text {
    if !post.isBlank { return Text(verbatim: post.text.split(whereSeparator: \.isNewline).joined(separator: " ")) }
    return model.pictures.has(post.id) ? Text("A post without text") : Text("Nothing written yet")
  }
}

/// Under the avatar: goes on with another post of a thread.
struct ComposerAddPost: View {
  let model: ComposerModel

  var body: some View {
    Button {
      model.addPost()
    } label: {
      VStack(spacing: 2) {
        Rectangle().fill(Color.gray.opacity(0.3)).frame(width: 2, height: 8)
        Image(systemName: "plus.circle").font(.title3)
      }
      .frame(minWidth: 44, minHeight: 44, alignment: .top)
      .contentShape(.rect)
    }
    .accessibilityLabel("Add a post")
    .accessibilityIdentifier("composer.addPost")
  }
}

/// How often a remote signer will ask, before it does.
struct ComposerSignerNote: View {
  let model: ComposerModel

  var body: some View {
    if let count = model.questions, count > 1, !model.isPosting {
      Text("Your signer is asked \(count) times: once for each post and each picture.")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.bottom, 6)
        // As the system's own bars: a larger one would take the room to write.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityIdentifier("composer.signerNote")
    }
  }
}
