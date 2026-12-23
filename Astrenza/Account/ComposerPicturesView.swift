import CoreTransferable
import HTTPFetch
import PhotosUI
import Pictures
import SwiftUI

/// The pictures of the post being written, between its text and what it quotes: thumbnails with a button to remove each
/// and one to say what it shows.
struct ComposerPictureStrip: View {
  let model: ComposerModel
  @State private var described: DraftPicture?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  var body: some View {
    let pictures = model.pictures
    if !pictures.items.isEmpty || pictures.adding > 0 {
      HStack(spacing: 8) {
        ForEach(Array(pictures.items.enumerated()), id: \.element.id) { index, picture in
          ComposerPictureTile(
            picture: picture, number: index + 1, thumbnail: pictures.thumbnails[picture.id], height: height,
            describe: { described = picture }, remove: { pictures.remove(picture) })
        }
        if pictures.adding > 0 {
          ProgressView()
            .frame(maxWidth: height)
            .frame(height: height)
            .background(Color.gray.opacity(0.15), in: .rect(cornerRadius: 10))
            .accessibilityLabel("Preparing pictures")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .disabled(model.isPosting)
      .padding(.vertical, 8)
      .task(id: pictures.items.map(\.id)) { await pictures.loadThumbnails() }
      .task(id: pictures.items.isEmpty) { await pictures.findServer() }
      .sheet(item: $described) { PictureDescriptionView(pictures: pictures, picture: $0) }
    }
  }

  /// Lower where the keyboard leaves little room to write: on a phone held sideways, and with a large text.
  private var height: CGFloat { verticalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize ? 64 : 96 }
}

private struct ComposerPictureTile: View {
  let picture: DraftPicture
  let number: Int
  let thumbnail: DecodedImage?
  let height: CGFloat
  let describe: () -> Void
  let remove: () -> Void

  var body: some View {
    Color.gray.opacity(0.15)
      .overlay {
        if let thumbnail { Image(decorative: thumbnail.cgImage, scale: 1).resizable().scaledToFill() }
      }
      .frame(maxWidth: width)
      .frame(height: height)
      .clipShape(.rect(cornerRadius: 10))
      .accessibilityElement()
      .accessibilityLabel(picture.alt.isEmpty ? Text("Picture \(number), not described") : Text(verbatim: picture.alt))
      .accessibilityIdentifier("composer.picture")
      .overlay(alignment: .bottomLeading) {
        Button(action: describe) {
          Label("ALT", systemImage: picture.alt.isEmpty ? "plus" : "checkmark")
            .font(.caption.weight(.semibold))
            .labelIconToTitleSpacing(3)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.65), in: .capsule)
            .padding(5)
            .frame(minHeight: height / 2, alignment: .bottomLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Describe picture \(number)")
        .accessibilityIdentifier("composer.picture.describe")
      }
      .overlay(alignment: .topTrailing) {
        Button(action: remove) {
          Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(.black.opacity(0.65), in: .circle)
            .padding(5)
            .frame(minWidth: 44, minHeight: height / 2, alignment: .topTrailing)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove picture \(number)")
        .accessibilityIdentifier("composer.picture.remove")
      }
      // The picture stays as high, and its buttons with it.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  /// Its own shape, as far as the two buttons leave room. Four of them side by side get narrower, so that all are seen.
  private var width: CGFloat { height * min(1.6, max(0.8, CGFloat(picture.width) / CGFloat(max(1, picture.height)))) }
}

/// Under the text: the button that adds pictures, and where they will go.
struct ComposerPictureBar: View {
  let model: ComposerModel
  @State private var picked: [PhotosPickerItem] = []

  var body: some View {
    @Bindable var pictures = model.pictures
    HStack(spacing: 8) {
      picker
        .labelStyle(.iconOnly)
        .font(.title3)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
        .disabled(model.isPosting || pictures.adding > 0 || pictures.room == 0)
        .accessibilityShowsLargeContentViewer()
        .accessibilityIdentifier("composer.addPictures")
        .padding(.leading, -10)
      status
        .font(.footnote)
        .foregroundStyle(.secondary)
      Spacer(minLength: 0)
    }
    // As the system's own bars: a larger one would take the room to write.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task { await model.addPictures(items.map { item in { await item.prepared() } }) }
    }
    // However the question closed: it may have found the account's own list.
    .onChange(of: pictures.isAskingForServer) { _, isAsking in
      if !isAsking { Task { await pictures.readServer() } }
    }
    .sheet(isPresented: $pictures.isAskingForServer) {
      NavigationStack {
        PictureServerView(writer: model.writer) { pictures.isAskingForServer = false }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel", role: .cancel) { pictures.isAskingForServer = false }
            }
          }
      }
    }
  }

  @ViewBuilder private var picker: some View {
    #if DEBUG
      if FixturePictures.replacesPicker {
        Button("Add pictures", systemImage: "photo.on.rectangle") {
          Task { await model.addPictures([FixturePictures.next()]) }
        }
      } else {
        systemPicker
      }
    #else
      systemPicker
    #endif
  }

  private var systemPicker: some View {
    // As it is stored: it is drawn again here anyway.
    PhotosPicker(
      selection: $picked, maxSelectionCount: max(1, model.pictures.room), selectionBehavior: .ordered,
      matching: .images, preferredItemEncoding: .current
    ) { Label("Add pictures", systemImage: "photo.on.rectangle") }
  }

  @ViewBuilder private var status: some View {
    let pictures = model.pictures
    if let number = pictures.uploading {
      Text("Uploading picture \(number) of \(pictures.items.count)…").accessibilityIdentifier("composer.uploading")
    } else if pictures.items.isEmpty {
      EmptyView()
    } else if let server = pictures.server?.server {
      Text("Post sends the pictures to \(server.name)")
        .accessibilityIdentifier("composer.pictureServer")
    } else if pictures.isLookingForServer {
      Text("Looking for your picture server…")
    } else if pictures.isServerUnknown {
      Button {
        Task { await pictures.findServer() }
      } label: {
        Text("Your picture server is not known. Look again").multilineTextAlignment(.leading)
      }
      .foregroundStyle(.tint)
      .disabled(model.isPosting)
      .accessibilityIdentifier("composer.findServer")
    } else {
      Button("Choose a server for pictures") { pictures.isAskingForServer = true }
        .foregroundStyle(.tint)
        .disabled(model.isPosting)
        .accessibilityIdentifier("composer.chooseServer")
    }
  }
}

/// What a picture shows, for people who cannot see it. Kept with the draft as it is typed.
private struct PictureDescriptionView: View {
  let pictures: ComposerPictures
  let picture: DraftPicture
  @State private var text = ""
  @FocusState private var isWriting: Bool
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        if let thumbnail = pictures.thumbnails[picture.id] {
          Section {
            Image(decorative: thumbnail.cgImage, scale: 1).resizable().scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: 200)
          }
          .listRowInsets(EdgeInsets())
        }
        Section {
          TextField("What does it show?", text: $text, axis: .vertical)
            .lineLimit(3...8)
            .focused($isWriting)
            .accessibilityIdentifier("picture.description")
        } footer: {
          Text("For people who cannot see the picture. It is published with your post.")
        }
      }
      .navigationTitle("Description")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("picture.done")
        }
      }
    }
    .onAppear {
      text = picture.alt
      isWriting = true
    }
    .onChange(of: text) { _, new in
      if new.count > ComposerPictures.altLimit { text = String(new.prefix(ComposerPictures.altLimit)) }
      pictures.describe(picture, new)
    }
  }
}

/// A picture as the system's picker hands it over: a copy in the app's caches, whose content goes no further than this.
private struct PickedPicture: Transferable {
  let result: Result<PreparedPicture, PictureProblem>

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      PickedPicture(
        result: Result { () throws(PictureProblem) in try PreparedPicture(consuming: received.file) })
    }
  }
}

extension PhotosPickerItem {
  fileprivate func prepared() async -> Result<PreparedPicture, PictureProblem> {
    let picked = try? await loadTransferable(type: PickedPicture.self)
    return picked?.result ?? .failure(.unreadable)
  }
}
