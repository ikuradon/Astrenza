import HomeTimeline
import NostrKit
import Pictures
import Store
import SwiftUI
import TimelineSources
import UIKit

/// What is written in the composer.
enum ComposerField: Hashable {
  case text
  case warning
}

/// The composer (docs/spec.md, W1, W2, W7 and W8): a sheet for one post or a thread. It can go on to another draft, for
/// which it begins anew, only as high as it was.
struct ComposerView: View {
  @State private var model: ComposerModel
  @State private var sheet = ComposerSheet()
  /// The account that writes is not the one shown: the title says which it is.
  private let isGuest: Bool
  /// Where what was copied is; a test has its own.
  private let clipboard: UIPasteboard

  init(writer: AccountWriter, place: DraftPlace, mentioning person: ComposedPerson? = nil, isGuest: Bool = false) {
    self.init(model: ComposerModel(writer: writer, place: place, mentioning: person), isGuest: isGuest)
  }

  init(model: ComposerModel, isGuest: Bool = false, clipboard: UIPasteboard = .general) {
    (self.isGuest, self.clipboard) = (isGuest, clipboard)
    _model = State(initialValue: model)
  }

  var body: some View {
    ComposerPage(model: model, sheet: sheet, isGuest: isGuest, clipboard: clipboard) {
      model = ComposerModel(writer: model.writer, place: $0)
    }
    .id(ObjectIdentifier(model))
  }
}

/// The post being written: the text and Post, above the text the post a reply answers, and below it the pictures, the one
/// a quote shows and the tools; of a thread the posts before and after it. However it closes, what was not posted stays as
/// the draft of its place.
private struct ComposerPage: View {
  @Bindable var model: ComposerModel
  let sheet: ComposerSheet
  let isGuest: Bool
  let clipboard: UIPasteboard
  let openDraft: (DraftPlace) -> Void
  @State private var posting: Task<Void, Never>?
  /// Pictures nobody described yet: whether to post them so.
  @State private var isReminding = false
  /// The picture whose description is written.
  @State private var described: DraftPicture?
  @State private var viewer = MediaViewerPresenter(videos: .app)
  @State private var textView: ComposerEditor
  @FocusState private var focus: ComposerField?
  @ScaledMetric(relativeTo: .body) private var avatar = TimelineLayoutPolicy.avatarSize
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.scenePhase) private var scenePhase

  init(
    model: ComposerModel, sheet: ComposerSheet, isGuest: Bool, clipboard: UIPasteboard,
    openDraft: @escaping (DraftPlace) -> Void
  ) {
    (self.model, self.sheet, self.isGuest) = (model, sheet, isGuest)
    (self.clipboard, self.openDraft) = (clipboard, openDraft)
    _textView = State(
      initialValue: ComposerEditor(
        clipboard: clipboard, add: { [weak model] in await model?.paste($0, isMore: $1) },
        measured: { [weak sheet] in sheet?.measured(text: $0) }))
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 0) {
        if model.showsAnswered, showsSubject, sheet.answeredLines > 0 {
          subject(lines: sheet.answeredLines)
            .accessibilityIdentifier("composer.answered")
            .padding(.bottom, 16)
            .background(alignment: .topLeading) { PostThreadLine(above: false, below: true).padding(.top, -8) }
        }
        parts
      }
      .padding([.horizontal, .top], ComposerSheet.margin)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        part(.banners) { banners }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { buttons }
    }
    .stands(as: sheet, mayClose: !model.isPosting) { dismiss() }
    // The keyboard is on its way out by then, and nothing at the top of a sheet keeps the buttons from its round corner.
    .overlay { MediaViewerOverlay(presenter: viewer).safeAreaPadding(.top, 12).ignoresSafeArea(.keyboard) }
    .interactiveDismissDisabled(model.isPosting || viewer.item != nil)
    // A switch of accounts waits for the composer of another account until it is closed.
    .holdsWriting(isGuest || model.isWritten)
    .task { await model.open() }
    // The text takes nothing before its draft is here.
    .onChange(of: model.isOpen, initial: true) { _, isOpen in
      if isOpen { focus = .text }
    }
    .onChange(of: viewer.item == nil) { _, isClosed in
      sheet.cover(!isClosed)
      if isClosed { focus = .text }
    }
    .task(id: focus) {
      if focus == .text { await textView.attach() }
    }
    .onChange(of: model.draft.id) { textView.show(model.text) }
    .task(id: model.subjectID) { await model.readSurroundings() }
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
    .modifier(DescriptionReminder(model: model, isShown: $isReminding, described: $described, post: post))
    .onDisappear { model.close() }
  }

  /// Everything but the answered post, which only shows where there is room to spare.
  @ViewBuilder private var parts: some View {
    part(.before) { ComposerNeighbour(model: model, number: model.index - 1) }
    HStack(alignment: .top, spacing: 10) {
      VStack(spacing: 0) {
        SheetAvatar(author: model.writer.account, profile: model.profile, size: avatar)
        if showsAddButton { ComposerAddPost(model: model) }
      }
      // The button is wider: the text would move when it comes. Nor does it count for the height, which follows the text.
      .frame(width: avatar, height: avatar, alignment: .top)
      VStack(alignment: .leading, spacing: 0) {
        part(.lines) {
          if showsAnswers {
            // The line is there before the name: the text would move when that comes.
            Text(verbatim: answeredName.map { String(localized: "Replying to \($0)") } ?? " ")
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .accessibilityIdentifier("composer.answers")
          }
          if model.isCovered { ComposerWarningField(model: model, focus: $focus) }
        }
        editor
      }
    }
    part(.pictures) { ComposerPictureStrip(model: model, described: $described, look: look) }
    part(.quote) {
      if model.showsQuoted, showsSubject {
        subject()
          .accessibilityIdentifier("composer.quoted")
          .padding(12)
          .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.3)) }
          .padding(.vertical, 12)
      }
    }
    part(.after) {
      ComposerNeighbour(model: model, number: model.index + 1)
      ComposerPictureStatus(model: model)
      ComposerSignerNote(model: model)
    }
    ComposerToolBar(model: model, focus: $focus, paste: textView.paste, openDraft: isGuest ? nil : openDraft)
      .padding(.horizontal, -ComposerSheet.margin)
  }

  /// As high as it wants to be while the sheet can grow for it. The stack stays when there is nothing in it, to say so.
  private func part(_ part: ComposerSheet.Part, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 0, content: content)
      .fixedSize(horizontal: false, vertical: !sheet.isFull)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        sheet.measured(part, $0)
      }
  }

  /// Over the keyboard, where they take room instead of covering what is written.
  private var banners: some View {
    VStack(spacing: 8) {
      if let problem = model.problem {
        BottomBanner(problem.message, systemImage: "exclamationmark.triangle")
          // Beside pictures a larger one is cut before it says why, and one that comes while somebody writes must leave
          // room for that.
          .dynamicTypeSize(...(hasPictures || problem == .draftNotKept ? DynamicTypeSize.xxxLarge : .accessibility5))
          .accessibilityIdentifier("composer.problem")
      }
      if model.writer.remote.wantsBanner { SignerBanner(remote: model.writer.remote) }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, model.problem == nil && !model.writer.remote.wantsBanner ? 0 : 8)
  }

  private func post() {
    posting = Task {
      await model.post()
      if model.isPosted { dismiss() }
    }
  }

  /// The viewer lies over the composer and not over the keyboard, which goes first.
  private func look(at picture: DraftPicture) {
    focus = nil
    Task {
      // Post may have been tapped meanwhile, and the composer closes when it is out.
      if let item = await model.pictures.viewed(picture), !model.isPosting, !model.isPosted { viewer.open(item) }
    }
  }

  private var hasPictures: Bool { model.pictures.has(model.draft.id) }

  /// Under the avatar, where the next post will stand; where there is no room for it the menu has the same.
  private var showsAddButton: Bool {
    model.canAddPost && !dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact
  }

  /// With pictures the largest text leaves no room to write.
  private func subject(lines: Int = .max) -> some View {
    ComposerSubjectPost(subject: model.subject, room: lines)
      .dynamicTypeSize(...(hasPictures ? DynamicTypeSize.accessibility2 : .accessibility5))
  }

  /// There it also gives way to the reason why nothing was posted, until the text is changed or posted again.
  private var showsSubject: Bool { !hasPictures || !dynamicTypeSize.isAccessibilitySize || model.problem == nil }

  /// It takes the room the sheet has for it, which grows with the text, and scrolls when there is no more, keeping the
  /// line being written in sight. Not a text field that grows inside a scroll view: that one left the line under the
  /// keyboard.
  private var editor: some View {
    TextEditor(text: $model.text, selection: $model.selection)
      .focused($focus, equals: .text)
      .disabled(!model.isOpen || model.isPosting)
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
      .overlay(alignment: .bottomTrailing) {
        ComposerPasteButton(model: model, clipboard: clipboard, paste: textView.paste)
      }
      // Its text would scroll over the line above it.
      .clipped()
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: { old, new in
        if new < old { textView.showCursor() }
      }
      // The editor's own margins, so its text lines up with what is around it; below another line the upper one is the
      // space between the two.
      .padding(.horizontal, -5)
      .padding(.top, showsAnswers || model.isCovered ? 0 : -ComposerSheet.inset)
  }

  private var title: Text {
    if let sending = model.sending { return Text("Sending \(sending.number) of \(sending.count)…") }
    let count = model.thread.posts.count
    if count > 1 { return Text("Post \(model.index + 1) of \(count)") }
    if model.thread.after != nil { return Text("Rest of the thread") }
    if isGuest {
      let name = NotSentSection.line(model.profile?.name ?? HomeKeyLabel.short(model.writer.account))
      return Text("Reply from \(name)")
    }
    return switch model.place {
    case .newPost, .another: Text("New post")
    case .reply: Text("Reply")
    case .quote: Text("Quote")
    }
  }

  private var prompt: Text {
    guard model.index == 0, model.thread.after == nil else { return Text("What comes next?") }
    return switch model.place {
    case .newPost, .another: Text("What's new?")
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
        let asks = AppPreferences.shared.remindsOfDescriptions && !model.pictures.undescribed.isEmpty
        if asks { isReminding = true } else { post() }
      } label: {
        if model.isPosting { ProgressView() } else { Text("Post") }
      }
      .buttonStyle(.glassProminent)
      .tint(.accentFill)
      .disabled(!model.canPost)
      .accessibilityIdentifier("composer.post")
    }
  }

  private var showsAnswers: Bool { model.showsAnswered && model.thread.after == nil && model.subject != .missing }

  private var answeredName: String? {
    guard case .post(let post) = model.subject else { return nil }
    return post.profile?.name ?? HomeKeyLabel.short(post.author)
  }
}
