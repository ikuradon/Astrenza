import Store
import SwiftUI
import UniformTypeIdentifiers

/// At the end of the row of tools: other ways to a picture, what was copied, who gets the post, and the drafts.
struct ComposerMenu: View {
  let model: ComposerModel
  let canAddPictures: Bool
  let pick: (ComposerPictureSource) -> Void
  let paste: ([NSItemProvider]) -> Void
  /// See `ComposerToolBar.openDraft`.
  let openDraft: ((DraftPlace) -> Void)?
  @State private var drafts: ComposerDraftList
  @State private var isShowingDrafts = false
  /// The draft that was tapped in the list, for when that has closed.
  @State private var chosen: DraftPlace?
  @State private var isDeleting = false
  @State private var isRemovingPost = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openComposerPreview) private var openPreview

  init(
    model: ComposerModel, canAddPictures: Bool, pick: @escaping (ComposerPictureSource) -> Void,
    paste: @escaping ([NSItemProvider]) -> Void, openDraft: ((DraftPlace) -> Void)?
  ) {
    (self.model, self.canAddPictures, self.pick) = (model, canAddPictures, pick)
    (self.paste, self.openDraft) = (paste, openDraft)
    _drafts = State(initialValue: ComposerDraftList(writer: model.home, besides: model.place))
  }

  var body: some View {
    Menu {
      Section {
        Group {
          if ComposerPictureSource.hasCamera {
            Button("Take a photo", systemImage: "camera") { pick(.camera) }
          }
          Button("Pictures from Files", systemImage: "folder") { pick(.files) }
        }
        .disabled(!canAddPictures)
        // Of any kind: what a post cannot have gets a sentence, and not a grey line. Words go in beside all the pictures
        // there can be, too.
        PasteButton(supportedContentTypes: [.item], payloadAction: paste)
      }
      Section {
        ComposerProtectionSwitch(model: model)
        Button("Preview", systemImage: "rectangle.and.text.magnifyingglass") { openPreview.handler() }
          .disabled(!model.canPost)
          .accessibilityIdentifier("composer.preview")
      }
      Section {
        if model.canRemovePost {
          Button("Remove this post", systemImage: "minus") {
            if model.hasContent(model.draft) { isRemovingPost = true } else { model.removePost() }
          }
        }
      }
      if let openDraft { draftSection(openDraft) }
      Section {
        Button("Delete draft", systemImage: "trash", role: .destructive) { isDeleting = true }
          .disabled(model.toKeep.isEmpty && model.pictures.items.isEmpty)
      }
    } label: {
      ComposerToolLabel(title: "More", symbol: "ellipsis")
    }
    .accessibilityIdentifier("composer.menu")
    .task { await drafts.read() }
    // Not an alert like the list's: with one here an animation never ended after another draft was opened (iOS 27.3).
    .confirmationDialog("Delete this draft?", isPresented: $isDeleting, titleVisibility: .visible) {
      Button("Delete draft", role: .destructive) {
        model.deleteDraft()
        dismiss()
      }
    } message: {
      Text("Its text and pictures are deleted from this device.")
    }
    .confirmationDialog("Remove this post?", isPresented: $isRemovingPost, titleVisibility: .visible) {
      Button("Remove post", role: .destructive) { model.removePost() }
    } message: {
      Text("Its text and pictures are deleted. The other posts stay.")
    }
    .sheet(isPresented: $isShowingDrafts, onDismiss: openChosen) {
      ComposerDraftsView(list: drafts) { place in
        chosen = place
        isShowingDrafts = false
      }
    }
  }

  private func draftSection(_ openDraft: @escaping (DraftPlace) -> Void) -> some View {
    Section {
      if model.place.isNewPost {
        Button("Keep this and write another", systemImage: "square.and.pencil") {
          Task { if await model.leave(puttingAside: true) { openDraft(.newPost) } }
        }
        .disabled(model.toKeep.isEmpty && model.pictures.items.isEmpty || model.pictures.adding > 0)
      }
      Button("Drafts (\(drafts.entries.count))", systemImage: "tray.full") { isShowingDrafts = true }
        .disabled(drafts.entries.isEmpty)
    }
  }

  private func openChosen() {
    guard let place = chosen else { return }
    chosen = nil
    Task { if await model.leave() { openDraft?(place) } }
  }
}
