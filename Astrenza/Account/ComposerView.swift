import AstrenzaDesign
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
  /// Where pictures are picked from as soon as the draft is here.
  @State private var source: ComposerPictureSource?
  /// The account it was opened for is not the one shown: the title says which it is.
  private let isGuest: Bool
  /// Where what was copied is; a test has its own.
  private let clipboard: UIPasteboard

  init(
    writer: AccountWriter, place: DraftPlace, mentioning person: ComposedPerson? = nil,
    picksFrom source: ComposerPictureSource? = nil, isGuest: Bool = false
  ) {
    self.init(model: ComposerModel(writer: writer, place: place, mentioning: person), isGuest: isGuest)
    _source = State(initialValue: source)
  }

  init(model: ComposerModel, isGuest: Bool = false, clipboard: UIPasteboard = .general) {
    (self.isGuest, self.clipboard) = (isGuest, clipboard)
    _model = State(initialValue: model)
  }

  var body: some View {
    ComposerPage(model: model, sheet: sheet, isGuest: isGuest, clipboard: clipboard, source: $source) {
      model = ComposerModel(writer: model.home, place: $0)
    }
    .id(ObjectIdentifier(model))
  }
}

/// The post being written: the text and Post, above the text the post a reply answers, and below it the pictures, the one
/// a quote shows, whom it tells and the tools; of a thread the posts before and after it. However it closes, what was not
/// posted stays as the draft of its place.
private struct ComposerPage: View {
  @Bindable var model: ComposerModel
  let sheet: ComposerSheet
  let isGuest: Bool
  let clipboard: UIPasteboard
  @Binding var source: ComposerPictureSource?
  let openDraft: (DraftPlace) -> Void
  @State private var posting: Task<Void, Never>?
  /// Pictures nobody described yet: whether to post them so.
  @State private var isReminding = false
  /// The picture whose description is written.
  @State private var described: DraftPicture?
  @State private var viewer = MediaViewerPresenter(videos: .app)
  @State private var textView: ComposerEditor
  @FocusState private var focus: ComposerField?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.scenePhase) private var scenePhase

  init(
    model: ComposerModel, sheet: ComposerSheet, isGuest: Bool, clipboard: UIPasteboard,
    source: Binding<ComposerPictureSource?>, openDraft: @escaping (DraftPlace) -> Void
  ) {
    (self.model, self.sheet, self.isGuest) = (model, sheet, isGuest)
    (self.clipboard, self.openDraft) = (clipboard, openDraft)
    _source = source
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
      .navigationTitle(title(naming: isGuest))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { buttons }
    }
    .stands(as: sheet, underHandle: !model.author.choices.isEmpty, mayClose: !model.isPosting) { dismiss() }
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
    .modifier(ComposerPreviewed(model: model))
    .onDisappear { model.close() }
  }

  /// Everything but the answered post, which only shows where there is room to spare.
  @ViewBuilder private var parts: some View {
    part(.before) { ComposerNeighbour(model: model, number: model.index - 1).dynamicTypeSize(...besideText) }
    HStack(alignment: .top, spacing: 10) {
      ComposerAvatar(model: model).dynamicTypeSize(...besideText)
      VStack(alignment: .leading, spacing: 0) {
        part(.lines) {
          if model.isCovered { ComposerWarningField(model: model, focus: $focus) }
        }
        editor
      }
    }
    // Under the avatar, to the next post of the thread.
    .background(alignment: .topLeading) {
      if model.thread.posts.count > model.index + 1 {
        PostThreadLine(above: false, below: true).padding(.top, -8).dynamicTypeSize(...besideText)
      }
    }
    part(.pictures) { ComposerPictureStrip(model: model, described: $described, look: look) }
    part(.quote) {
      if model.showsQuoted, showsSubject {
        subject()
          .accessibilityIdentifier("composer.quoted")
          .padding(Space.card)
          .cardBorder()
          .padding(.vertical, Space.wide)
      }
    }
    part(.after) {
      ComposerNeighbour(model: model, number: model.index + 1).dynamicTypeSize(...besideText)
      ComposerPictureStatus(model: model)
      ComposerProtectedNote(model: model, isShort: isTight)
      ComposerSignerNote(model: model)
    }
    if verticalSizeClass != .compact { ComposerPeopleLine(model: model) }
    ComposerToolBar(
      model: model, focus: $focus, editor: textView, source: $source, openDraft: isGuest ? nil : openDraft
    )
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
        Banner(problem.message, systemImage: "exclamationmark.triangle")
          // Beside pictures a larger one is cut before it says why, or before it names the app to allow the camera for, and
          // one that comes while somebody writes must leave room for that.
          .dynamicTypeSize(
            ...(hasPictures || [.draftNotKept, .cameraDenied].contains(problem)
              ? GrowthLimit.tool.size : .accessibility5)
          )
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

  /// With pictures the largest text leaves no room to write: all the rest is drawn smaller there.
  private var isTight: Bool { hasPictures && dynamicTypeSize.isAccessibilitySize }

  /// Of the column with the avatar. Held sideways the largest one is higher than what the keyboard leaves of the phone.
  private var besideText: DynamicTypeSize {
    isTight || verticalSizeClass == .compact ? .accessibility2 : .accessibility5
  }

  private func subject(lines: Int = .max) -> some View {
    // A line of it makes room for the one that says that the post is protected.
    ComposerSubjectPost(subject: model.subject, room: isTight ? min(lines, model.isProtected ? 1 : 2) : lines)
      .dynamicTypeSize(...(isTight ? GrowthLimit.tool.size : .accessibility5))
  }

  /// Beside pictures it gives way to the reason why nothing was posted, until the text is changed or posted again.
  private var showsSubject: Bool { !hasPictures || model.problem == nil }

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
            .foregroundStyle(.textSecondary)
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
      .padding(.top, model.isCovered ? 0 : -ComposerSheet.inset)
  }

  private func title(naming: Bool) -> Text {
    if let sending = model.sending { return Text("Sending \(sending.number) of \(sending.count)…") }
    let count = model.thread.posts.count
    if count > 1 { return Text("Post \(model.index + 1) of \(count)") }
    if model.thread.after != nil { return Text("Rest of the thread") }
    if naming, model.writer === model.home {
      return Text("Reply from \(model.author.name)")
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
    if !model.author.choices.isEmpty {
      ToolbarItem(placement: .principal) { ComposerAccountPill(model: model, title: title(naming: false)) }
    }
    ToolbarItem(placement: .confirmationAction) {
      MainBarButton {
        let asks = AppPreferences.shared.remindsOfDescriptions && !model.pictures.undescribed.isEmpty
        if asks { isReminding = true } else { post() }
      } label: {
        if model.isPosting { ProgressView() } else { Text("Post") }
      }
      .disabled(!model.canPost)
      .accessibilityIdentifier("composer.post")
    }
  }
}
