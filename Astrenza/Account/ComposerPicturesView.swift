import HTTPFetch
import Pictures
import SwiftUI

/// The pictures of the post being written, between its text and what it quotes: thumbnails with a button to remove each
/// and one to say what it shows. A tap shows one large, and held it can be moved to another place.
struct ComposerPictureStrip: View {
  let model: ComposerModel
  @Binding var described: DraftPicture?
  let look: (DraftPicture) -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  var body: some View {
    let pictures = model.pictures
    let items = pictures.items(of: model.draft.id)
    // The container stays while the pictures of a post come and go, and the sheet with it.
    HStack(spacing: 8) {
      ForEach(items) { picture in tile(picture, among: items) }
        .reorderable()
      if pictures.adding > 0 {
        RoundedRectangle(cornerRadius: 10)
          .fill(Color.gray.opacity(0.15))
          .overlay { LoadingPlanet(size: .picture) }
          .frame(maxWidth: height)
          .frame(height: height)
          .accessibilityElement()
          .accessibilityLabel("Preparing pictures")
      }
    }
    .reorderContainer(for: DraftPicture.self, isEnabled: items.count > 1) { difference in
      let next: DraftPicture.ID? =
        switch difference.destination.position {
        case .before(let id): id
        case .end: nil
        }
      for id in difference.sources { pictures.move(id, before: next) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .disabled(model.isPosting)
    .padding(.vertical, items.isEmpty && pictures.adding == 0 ? 0 : 8)
    .task(id: pictures.items.map(\.id)) { await pictures.loadThumbnails() }
    // Each account has its own.
    .task(id: pictures.items.isEmpty ? nil : model.writer.account) { await pictures.findServer() }
    .sheet(item: $described) { PictureDescriptionView(pictures: pictures, picture: $0) }
  }

  private func tile(_ picture: DraftPicture, among items: [DraftPicture]) -> some View {
    let pictures = model.pictures
    let index = items.firstIndex { $0.id == picture.id } ?? 0
    return ComposerPictureTile(
      picture: picture, number: index + 1, thumbnail: pictures.thumbnails[picture.sha256], height: height,
      look: { look(picture) }, describe: { described = picture }, remove: { pictures.remove(picture) },
      moveEarlier: index == 0 ? nil : { pictures.move(picture.id, before: items[index - 1].id) },
      moveLater: index == items.count - 1 ? nil : { pictures.move(items[index + 1].id, before: picture.id) })
  }

  /// Lower where the keyboard leaves little room to write: on a phone held sideways, and with a large text.
  private var height: CGFloat { verticalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize ? 64 : 96 }
}

private struct ComposerPictureTile: View {
  let picture: DraftPicture
  let number: Int
  let thumbnail: DecodedImage?
  let height: CGFloat
  let look: () -> Void
  let describe: () -> Void
  let remove: () -> Void
  /// What a drag does, for those who cannot make one; nil at that end.
  let moveEarlier: (() -> Void)?
  let moveLater: (() -> Void)?

  var body: some View {
    Button(action: look) {
      Color.gray.opacity(0.15)
        .overlay {
          if let thumbnail { Image(decorative: thumbnail.cgImage, scale: 1).resizable().scaledToFill() }
        }
        .frame(maxWidth: width)
        .frame(height: height)
        .clipShape(.rect(cornerRadius: 10))
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityActions {
      if let moveEarlier { Button("Move earlier", action: moveEarlier) }
      if let moveLater { Button("Move later", action: moveLater) }
    }
    .accessibilityLabel(picture.alt.isEmpty ? Text("Picture \(number), not described") : Text(verbatim: picture.alt))
    .accessibilityValue(
      isStill
        ? Text("Posted without its movement", comment: "A moving picture (GIF), read by VoiceOver") : Text(verbatim: "")
    )
    .accessibilityIdentifier("composer.picture")
    .overlay {
      if isStill { GeometryReader { ComposerStillBadge(hasRoom: $0.size.width >= 92) }.allowsHitTesting(false) }
    }
    .overlay(alignment: .bottomLeading) {
      Button(action: describe) {
        Label("ALT", systemImage: picture.alt.isEmpty ? "plus" : "checkmark")
          .font(.caption.weight(.semibold))
          .labelIconToTitleSpacing(3)
          .fixedSize()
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

  /// It moved, and does not in the post.
  private var isStill: Bool { picture.lost == .movement }

  /// Its own shape, as far as the two buttons leave room. Four of them side by side get narrower, so that all are seen.
  private var width: CGFloat { max(77, height * min(1.6, CGFloat(picture.width) / CGFloat(max(1, picture.height)))) }
}

/// Over the tools: where the pictures will go. Without pictures there is nothing to say.
struct ComposerPictureStatus: View {
  let model: ComposerModel

  var body: some View {
    @Bindable var pictures = model.pictures
    // The container stays while what it says comes and goes, and the sheet with it.
    HStack(spacing: 0) { status }
      .font(.footnote)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, pictures.items.isEmpty ? 0 : 6)
      // As the system's own bars: a larger one would take the room to write.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      // However the question closed: it may have found the account's own list.
      .onChange(of: pictures.isAskingForServer) { _, isAsking in
        if !isAsking { Task { await pictures.readServer() } }
      }
      .sheet(isPresented: $pictures.isAskingForServer) {
        NavigationStack {
          PictureServerView(model: PictureServerModel(writer: model.writer)) { pictures.isAskingForServer = false }
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", role: .cancel) { pictures.isAskingForServer = false }
              }
            }
        }
      }
  }

  @ViewBuilder private var status: some View {
    let pictures = model.pictures
    if let number = pictures.uploading {
      let share = pictures.sent.map(LoadingShare.portion)
      HStack(spacing: 6) {
        LoadingPlanet(size: .small, share: share).accessibilityHidden(true)
        Text("Uploading picture \(number) of \(pictures.items.count)…")
      }
      .accessibilityElement(children: .combine)
      .accessibilityValue(share)
      .accessibilityIdentifier("composer.uploading")
    } else if pictures.items.isEmpty || model.sending != nil {
      EmptyView()
    } else if let server = pictures.server?.server {
      Text("Post sends the pictures to \(server.name)")
        .accessibilityIdentifier("composer.pictureServer")
    } else if pictures.isLookingForServer {
      Text("Looking for your upload server…")
    } else if pictures.isServerUnknown {
      Button {
        Task { await pictures.findServer() }
      } label: {
        Text("Your upload server is not known. Look again").multilineTextAlignment(.leading)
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
        if let thumbnail = pictures.thumbnails[picture.sha256] {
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

/// On the thumbnail of a picture that moved and will not in the post: a word, or a sign where a narrow picture has no room
/// for it beside the button that removes it. VoiceOver reads it as the value of the picture.
private struct ComposerStillBadge: View {
  let hasRoom: Bool

  var body: some View {
    Group {
      if hasRoom {
        Text("Still", comment: "On the thumbnail of a moving picture (GIF), of which only the first picture is posted")
      } else {
        Image(systemName: "play.slash.fill")
      }
    }
    .font(.caption.weight(.semibold))
    .foregroundStyle(.white)
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(.black.opacity(0.65), in: .capsule)
    .padding(5)
    // Higher, it would reach the button below it.
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .accessibilityHidden(true)
  }
}
