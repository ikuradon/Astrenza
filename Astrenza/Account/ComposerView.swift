import HomeTimeline
import NostrKit
import Store
import SwiftUI
import TimelineSources

/// The composer (docs/spec.md, W1, W2 and W7): a sheet with the text and Post, and above the text the post a reply
/// answers. However it closes, a text that was not posted stays as the draft of its place.
struct ComposerView: View {
  @State private var model: ComposerModel
  @FocusState private var isWriting: Bool
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  init(writer: AccountWriter, place: DraftPlace) {
    _model = State(initialValue: ComposerModel(writer: writer, place: place))
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 0) {
        if model.place != .newPost { ComposerAnsweredPost(answered: model.answered) }
        HStack(alignment: .top, spacing: 10) {
          HomeAvatarCircle(author: model.writer.account, profile: model.profile, picturesReady: 0, size: avatar)
          VStack(alignment: .leading, spacing: 0) {
            if let name = answeredName {
              Text("Replying to \(name)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("composer.answers")
            }
            editor
          }
        }
      }
      .padding([.horizontal, .top], 16)
      .safeAreaInset(edge: .bottom) {
        if let problem = model.problem {
          BottomBanner(problem.message, systemImage: "exclamationmark.triangle")
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("composer.problem")
        }
      }
      .navigationTitle(model.place == .newPost ? "New post" : "Reply")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { buttons }
    }
    .interactiveDismissDisabled(model.isPosting)
    .onAppear {
      model.open()
      isWriting = true
    }
    .task { await model.readSurroundings() }
    // While the person pauses, so that a crash loses little.
    .task(id: model.text) {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { model.keepDraft() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { model.keepDraft() }
    }
    .onChange(of: model.problem) { _, problem in
      guard let problem else { return }
      isWriting = true
      AccessibilityNotification.Announcement(problem.message).post()
    }
    .onDisappear { model.keepDraft() }
  }

  /// It takes the room down to the keyboard and scrolls in it, keeping the line being written in sight. Not a text field
  /// that grows inside a scroll view: that one left the line under the keyboard.
  private var editor: some View {
    TextEditor(text: $model.text)
      .focused($isWriting)
      .disabled(model.isPosting)
      .scrollContentBackground(.hidden)
      .accessibilityLabel(prompt)
      .accessibilityIdentifier("composer.text")
      .overlay(alignment: .topLeading) {
        if model.text.isEmpty {
          prompt
            .foregroundStyle(.tertiary)
            .padding(.leading, 5)
            .padding(.top, 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      // Its text would scroll over the line above it.
      .clipped()
      // The editor's own margins, so its text lines up with what is around it; below the line that names who is
      // answered the upper one is the space between the two.
      .padding(.horizontal, -5)
      .padding(.top, answeredName == nil ? -8 : 0)
  }

  private var prompt: Text { model.place == .newPost ? Text("What's new?") : Text("Your reply") }

  @ToolbarContentBuilder private var buttons: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Cancel", role: .cancel) { dismiss() }
        .disabled(model.isPosting)
        .accessibilityHint("Keeps the text as a draft")
        .accessibilityIdentifier("composer.cancel")
    }
    ToolbarItem(placement: .confirmationAction) {
      Button {
        Task {
          await model.post()
          if model.isPosted { dismiss() }
        }
      } label: {
        if model.isPosting { ProgressView() } else { Text("Post") }
      }
      .buttonStyle(.glassProminent)
      .disabled(!model.canPost)
      .accessibilityIdentifier("composer.post")
    }
  }

  private var answeredName: String? {
    guard case .post(let post) = model.answered else { return nil }
    return post.profile?.name ?? HomeKeyLabel.short(post.author)
  }
}

/// The post a reply answers: its author and the start of its text, to be read and not tapped.
private struct ComposerAnsweredPost: View {
  let answered: ComposerModel.Answered
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  /// Fewer where they would leave no room to write: with a large text, and on a phone held sideways.
  private var lines: Int {
    if verticalSizeClass == .compact { return 1 }
    return dynamicTypeSize.isAccessibilitySize ? 2 : 5
  }

  var body: some View {
    Group {
      switch answered {
      case .loading: PostMissingRow(missing: .loading)
      case .missing: PostMissingRow(missing: .notFound)
      case .post(let post):
        HStack(alignment: .top, spacing: 10) {
          HomeAvatarCircle(author: post.author, profile: post.profile, picturesReady: 0, size: avatar)
          VStack(alignment: .leading, spacing: 4) {
            HomeNameLine(
              author: post.author, profile: post.profile, picturesReady: 0, verified: false, createdAt: post.createdAt)
            text(of: post).lineLimit(lines)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.bottom, 16)
    .background(alignment: .topLeading) { PostThreadLine(above: false, below: true).padding(.top, -8) }
    // The links in its text would take a tap.
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("composer.answered")
  }

  private func text(of post: HomePost) -> Text {
    if let warning = post.contentWarning {
      return Text(warning.isEmpty ? "Content warning" : "Content warning: \(warning)").foregroundStyle(.secondary)
    }
    if post.runs.isEmpty { return Text("A post without text").foregroundStyle(.secondary) }
    return HomeRichText.text(post.runs, names: post.mentionNames, style: .body, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }
}
