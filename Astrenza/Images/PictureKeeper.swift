import HTTPFetch
import Observation
import Photos
import Resolvers
import SwiftUI
import UIKit

/// Why the original of a picture is not there, or was not kept.
enum OriginalProblem: Hashable, Sendable {
  case notLoaded
  case tooLarge
  /// The user does not let the app add to their photos.
  case notAllowed
  case notSaved
}

/// What the user does with a picture of a post: copy, save or share it (docs/spec.md, "Long press"). Always the original,
/// byte for byte as its site has it, and not what a list shows of it. It is loaded at the tap; `PictureSign` says so, and
/// what came of it. One at a time: another tap ends the one before.
@MainActor @Observable
final class PictureKeeper {
  enum Use: Hashable, Sendable {
    case copy
    case photos
    case files
    case share
  }

  enum State: Equatable {
    case loading(LoadingShare?)
    case copied
    case saved
    case failed(OriginalProblem, address: String)
  }

  /// What it does, for the tests to stand in for.
  struct Parts {
    var load: @Sendable (_ address: String) async -> ImageCache.Download
    /// Called once the bytes are known to be a picture.
    var store: @Sendable (Data, _ address: String) async -> Void
    var mayAddPhotos: @Sendable () async -> Bool
    var add: @Sendable (PictureFile) async -> Bool
    var copy: @MainActor (PictureFile) -> Void
    /// Opens iOS' sheet for the file, and says which.
    var hand: @MainActor (URL, Use) -> UIViewController?
  }

  static let shared = PictureKeeper(.app)

  private(set) var state: State? {
    didSet { if let words = state?.spoken, state != oldValue { AccessibilityNotification.Announcement(words).post() } }
  }
  @ObservationIgnored private let parts: Parts
  @ObservationIgnored private var task: Task<Void, Never>?
  /// Counts the taps: what an earlier one still hears is for nobody.
  @ObservationIgnored private var run = 0
  /// The sheet for a file, while it is open.
  @ObservationIgnored private weak var sheet: UIViewController?

  init(_ parts: Parts) { self.parts = parts }

  func take(_ address: String, for use: Use) {
    close()
    let run = run
    state = .loading(nil)
    task = Task { [parts] in
      // Asked first: without it nothing is to be loaded.
      if use == .photos, await !parts.mayAddPhotos() { return end(run, .failed(.notAllowed, address: address)) }
      let download = await LoadProgress.tell(
        { part in Task { @MainActor in self.hears(part, run) } }, of: { await parts.load(address) })
      guard !Task.isCancelled else { return }
      switch download {
      case .tooLarge: end(run, .failed(.tooLarge, address: address))
      case .failed: end(run, .failed(.notLoaded, address: address))
      case .bytes(let bytes):
        guard let file = PictureFile(bytes, from: address) else {
          return end(run, .failed(.notLoaded, address: address))
        }
        await parts.store(bytes, address)
        if !Task.isCancelled { await keep(file, of: address, for: use, run) }
      }
    }
  }

  /// Ends what is being loaded, and takes what it said away.
  func close() {
    task?.cancel()
    run += 1
    state = nil
  }

  /// A notification was tapped: what is open over the tabs closes.
  func makeWay() {
    close()
    sheet?.presentingViewController?.dismiss(animated: false)
  }

  private func keep(_ file: PictureFile, of address: String, for use: Use, _ run: Int) async {
    switch use {
    case .copy:
      parts.copy(file)
      end(run, .copied)
    case .photos:
      let isSaved = await parts.add(file)
      end(run, isSaved ? .saved : .failed(.notSaved, address: address))
    case .files, .share:
      guard let url = await file.written() else { return end(run, .failed(.notLoaded, address: address)) }
      guard self.run == run else { return }
      state = nil
      sheet = parts.hand(url, use)
    }
  }

  private func hears(_ part: Double, _ run: Int) {
    if self.run == run, case .loading = state { state = .loading(.portion(part)) }
  }

  private func end(_ run: Int, _ state: State) {
    guard self.run == run else { return }
    self.state = state
    // A problem stays until it is closed: it has a button.
    if case .failed = state { return }
    task = Task {
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled, self.run == run { self.state = nil }
    }
  }
}

extension PictureKeeper.State {
  /// In full for VoiceOver, once: how much is there it says when it is asked.
  fileprivate var spoken: String? {
    switch self {
    case .loading(let share): share == nil ? String(localized: "Loading the original") : nil
    case .copied: String(localized: "Copied")
    case .saved: String(localized: "Saved to Photos")
    case .failed(let problem, _): problem.words
    }
  }
}

extension OriginalProblem {
  var words: String {
    switch self {
    case .notLoaded: String(localized: "The original could not be loaded.")
    case .tooLarge: String(localized: "The original is too large for the app: more than 20 MB.")
    case .notAllowed: String(localized: "Astrenza may not add to your photos. You can allow it in the Settings app.")
    case .notSaved: String(localized: "The picture could not be saved to Photos.")
    }
  }
}

extension PictureKeeper.Parts {
  /// The app's own. The lists' cache has the original already when a list loaded it from its site.
  static let app = PictureKeeper.Parts(
    load: { address in await MainActor.run { ResolverDisplay.shared.images }?.originalBytes(address) ?? .failed },
    store: { bytes, address in await MainActor.run { ResolverDisplay.shared.images }?.store(bytes, for: address) },
    mayAddPhotos: {
      switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
      case .authorized, .limited: true
      default: false
      }
    },
    add: addToPhotos,
    copy: { UIPasteboard.general.setData($0.bytes, forPasteboardType: $0.type.identifier) },
    hand: hand)

  /// The bytes as they are: Photos makes its own small pictures.
  nonisolated private static let addToPhotos: @Sendable (PictureFile) async -> Bool = { file in
    do {
      try await PHPhotoLibrary.shared().performChanges { @Sendable in
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = file.fileName
        options.uniformTypeIdentifier = file.type.identifier
        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: file.bytes, options: options)
      }
      return true
    } catch {
      return false
    }
  }

  /// Over whatever is on the screen: a cell of the timeline has nothing of SwiftUI's to open a sheet with.
  @MainActor private static func hand(_ file: URL, _ use: PictureKeeper.Use) -> UIViewController? {
    guard var top = WebLinks.window?.rootViewController else { return nil }
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    let sheet = sheet(for: file, use, over: top.view)
    top.present(sheet, animated: true)
    return sheet
  }

  @MainActor static func sheet(for file: URL, _ use: PictureKeeper.Use, over view: UIView) -> UIViewController {
    guard use == .share else { return UIDocumentPickerViewController(forExporting: [file], asCopy: true) }
    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    // An iPad shows it as a popover, and ends the app when it is not told where that stands.
    sheet.popoverPresentationController?.sourceView = view
    sheet.popoverPresentationController?.sourceRect = CGRect(
      x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
    sheet.popoverPresentationController?.permittedArrowDirections = []
    return sheet
  }
}
