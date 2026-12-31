import AVFoundation
import CoreTransferable
import PhotosUI
import Pictures
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Where pictures come from. Each is drawn again before it is kept, so that nothing of the original goes out
/// (`PreparedPicture`).
enum ComposerPictureSource {
  case photos
  case camera
  case files

  /// One in the Files app, which stays as it is. It may have to be fetched first. A copy of it is drawn, which costs no
  /// room beside it: the file itself can become shorter while it is read, and one of any size is not to be held in memory.
  static func file(_ url: URL) -> ComposerPictures.Pick {
    {
      await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async {
          let isOpened = url.startAccessingSecurityScopedResource()
          defer { if isOpened { url.stopAccessingSecurityScopedResource() } }
          let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
          NSFileCoordinator().coordinate(readingItemAt: url, error: nil) {
            try? FileManager.default.copyItem(at: $0, to: copy)
          }
          done.resume(
            returning: Result { () throws(PictureProblem) in try PreparedPicture(consuming: copy) })
        }
      }
    }
  }

  /// One the camera just took. It is nowhere but here.
  static func taken(_ photo: UIImage) -> ComposerPictures.Pick {
    { prepared(photo.jpegData(compressionQuality: 0.95)) }
  }

  static func prepared(_ data: Data?) -> Result<PreparedPicture, PictureProblem> {
    guard let data else { return .failure(.unreadable) }
    return Result { () throws(PictureProblem) in try PreparedPicture(redrawing: data) }
  }

  /// Not in the simulator.
  @MainActor static var hasCamera: Bool {
    #if DEBUG
      if FixturePictures.replacesPicker { return true }
    #endif
    return UIImagePickerController.isSourceTypeAvailable(.camera)
  }
}

extension View {
  /// Opens where the pictures are picked from, and adds them to the post being written.
  func picksPictures(for model: ComposerModel, from source: Binding<ComposerPictureSource?>) -> some View {
    modifier(PicturePicking(model: model, source: source))
  }
}

private struct PicturePicking: ViewModifier {
  let model: ComposerModel
  @Binding var source: ComposerPictureSource?
  @State private var picked: [PhotosPickerItem] = []
  /// The camera may be used.
  @State private var isTaking = false

  func body(content: Content) -> some View {
    content
      // As it is stored: it is drawn again here anyway.
      .photosPicker(
        isPresented: isOpen(.photos), selection: $picked,
        maxSelectionCount: max(1, model.pictures.room(in: model.draft.id)), selectionBehavior: .ordered,
        matching: .images, preferredItemEncoding: .current
      )
      .onChange(of: picked) { _, items in
        guard !items.isEmpty else { return }
        picked = []
        add(items.map { item in { await item.prepared() } })
      }
      .fileImporter(isPresented: isOpen(.files), allowedContentTypes: [.image], allowsMultipleSelection: true) {
        if let files = try? $0.get() { add(files.map(ComposerPictureSource.file)) }
      }
      .fullScreenCover(isPresented: $isTaking) {
        Camera { photo in
          isTaking = false
          if let photo { add([ComposerPictureSource.taken(photo)]) }
        }
        .ignoresSafeArea()
        // The composer is not on the screen behind it.
        .holdsWriting(true)
      }
      .onChange(of: source) { _, new in
        guard new == .camera else { return }
        source = nil
        Task {
          // Whoever said no before is not asked again by the system.
          if await AVCaptureDevice.requestAccess(for: .video) { isTaking = true } else { model.refuse(.cameraDenied) }
        }
      }
  }

  private func isOpen(_ wanted: ComposerPictureSource) -> Binding<Bool> {
    Binding(get: { source == wanted }, set: { if !$0, source == wanted { source = nil } })
  }

  private func add(_ picks: [ComposerPictures.Pick]) {
    guard !picks.isEmpty else { return }
    Task { await model.addPictures(picks) }
  }
}

/// The system's camera, for one photo (decision 0014).
private struct Camera: UIViewControllerRepresentable {
  /// Nil: none was taken.
  let done: (UIImage?) -> Void

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let camera = UIImagePickerController()
    camera.sourceType = .camera
    camera.delegate = context.coordinator
    return camera
  }

  func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(done: done) }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let done: (UIImage?) -> Void

    init(done: @escaping (UIImage?) -> Void) { self.done = done }

    func imagePickerController(
      _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      done(info[.originalImage] as? UIImage)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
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
