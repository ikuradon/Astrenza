import HomeTimeline
import NostrKit
import Store
import SwiftUI
import TimelineSources

/// What is written in the composer.
enum ComposerField: Hashable {
  case text
  case warning
}

/// The composer (docs/spec.md, W1, W2, W7 and W8): a sheet with the text and Post, above the text the post a reply
/// answers, and below it the pictures, the one a quote shows and the tools. However it closes, what was not posted stays
/// as the draft of its place.
struct ComposerView: View {
  @State private var model: ComposerModel
  /// The account that writes is not the one shown: the title says which it is.
  private let isGuest: Bool
  @State private var posting: Task<Void, Never>?
  @FocusState private var focus: ComposerField?
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.scenePhase) private var scenePhase

  init(writer: AccountWriter, place: DraftPlace, mentioning person: ComposedPerson? = nil, isGuest: Bool = false) {
    self.init(model: ComposerModel(writer: writer, place: place, mentioning: person), isGuest: isGuest)
  }

  init(model: ComposerModel, isGuest: Bool = false) {
    self.isGuest = isGuest
    _model = State(initialValue: model)
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 0) {
        if case .reply = model.place, showsSubject {
          subject
            .accessibilityIdentifier("composer.answered")
            .padding(.bottom, 16)
            .background(alignment: .topLeading) { PostThreadLine(above: false, below: true).padding(.top, -8) }
        }
        HStack(alignment: .top, spacing: 10) {
          SheetAvatar(author: model.writer.account, profile: model.profile, size: avatar)
          VStack(alignment: .leading, spacing: 0) {
            if let name = answeredName {
              Text("Replying to \(name)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("composer.answers")
            }
            if model.isCovered { ComposerWarningField(model: model, focus: $focus) }
            editor
          }
        }
        ComposerPictureStrip(model: model)
        if case .quote = model.place, showsSubject {
          subject
            .accessibilityIdentifier("composer.quoted")
            .padding(12)
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.3)) }
            .padding(.vertical, 12)
        }
        ComposerPictureStatus(model: model)
        ComposerToolBar(model: model, focus: $focus)
          .padding(.horizontal, -16)
      }
      .padding([.horizontal, .top], 16)
      .safeAreaInset(edge: .bottom) {
        if let problem = model.problem {
          BottomBanner(problem.message, systemImage: "exclamationmark.triangle")
            // Beside pictures a larger one is cut before it says why.
            .dynamicTypeSize(...(hasPictures ? DynamicTypeSize.xxxLarge : .accessibility5))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("composer.problem")
        }
      }
      .signerInset(model.writer.remote)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { buttons }
    }
    .interactiveDismissDisabled(model.isPosting)
    .onAppear {
      model.open()
      focus = .text
    }
    .task { await model.readSurroundings() }
    // While the person pauses, so that a crash loses little.
    .task(id: model.toKeep) {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { model.keepDraft() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active { model.keepDraft() }
    }
    .onChange(of: model.problem) { _, problem in
      guard let problem else { return }
      if focus == nil { focus = .text }
      AccessibilityNotification.Announcement(problem.message).post()
    }
    .onDisappear {
      model.keepDraft()
      model.pictures.close()
    }
  }

  private var hasPictures: Bool { !model.pictures.items.isEmpty }

  /// With pictures the largest text leaves no room to write.
  private var subject: some View {
    ComposerSubjectPost(subject: model.subject)
      .dynamicTypeSize(...(hasPictures ? DynamicTypeSize.accessibility2 : .accessibility5))
  }

  /// There it also gives way to the reason why nothing was posted, until the text is changed or posted again.
  private var showsSubject: Bool { !hasPictures || !dynamicTypeSize.isAccessibilitySize || model.problem == nil }

  /// It takes the room down to the keyboard and scrolls in it, keeping the line being written in sight. Not a text field
  /// that grows inside a scroll view: that one left the line under the keyboard.
  private var editor: some View {
    TextEditor(text: $model.text, selection: $model.selection)
      .focused($focus, equals: .text)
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
      // The editor's own margins, so its text lines up with what is around it; below another line the upper one is the
      // space between the two.
      .padding(.horizontal, -5)
      .padding(.top, answeredName == nil && !model.isCovered ? -8 : 0)
  }

  private var title: Text {
    if isGuest {
      let name = NotSentSection.line(model.profile?.name ?? HomeKeyLabel.short(model.writer.account))
      return Text("Reply from \(name)")
    }
    return switch model.place {
    case .newPost: Text("New post")
    case .reply: Text("Reply")
    case .quote: Text("Quote")
    }
  }

  private var prompt: Text {
    switch model.place {
    case .newPost: Text("What's new?")
    case .reply: Text("Your reply")
    case .quote: Text("Your comment")
    }
  }

  @ToolbarContentBuilder private var buttons: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Cancel", role: .cancel) {
        // An upload can be stopped, also while the signer is asked to allow it, and the composer stays. A signer may never
        // answer: nobody has to wait for it here. A post that is on its way cannot be called back.
        if model.pictures.isUploading {
          model.pictures.stopUpload()
        } else {
          posting?.cancel()
          dismiss()
        }
      }
      .disabled(model.isPosting && !model.pictures.isUploading && !model.writer.remote.isWaiting)
      .accessibilityHint(model.pictures.isUploading ? "Stops the upload" : "Keeps the text as a draft")
      .accessibilityIdentifier("composer.cancel")
    }
    ToolbarItem(placement: .confirmationAction) {
      Button {
        posting = Task {
          await model.post()
          if model.isPosted { dismiss() }
        }
      } label: {
        if model.isPosting { ProgressView() } else { Text("Post") }
      }
      .buttonStyle(.glassProminent)
      .tint(.accentFill)
      .disabled(!model.canPost)
      .accessibilityIdentifier("composer.post")
    }
  }

  private var answeredName: String? {
    guard case .reply = model.place, case .post(let post) = model.subject else { return nil }
    return post.profile?.name ?? HomeKeyLabel.short(post.author)
  }
}

/// The post a reply answers or a quote shows: its author and the start of its text, to be read and not tapped.
private struct ComposerSubjectPost: View {
  let subject: ComposerModel.Subject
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
      switch subject {
      case .loading: PostMissingRow(missing: .loading)
      case .missing: PostMissingRow(missing: .notFound)
      case .post(let post):
        HStack(alignment: .top, spacing: 10) {
          // Read once: a profile that is not stored does not come.
          SheetAvatar(
            author: post.author, profile: post.profile ?? HomeProfile(name: nil, picture: nil), size: avatar)
          VStack(alignment: .leading, spacing: 4) {
            HomeNameLine(
              author: post.author, profile: post.profile, picturesReady: 0, createdAt: post.createdAt)
            text(of: post).lineLimit(lines)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    // The links in its text would take a tap.
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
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
