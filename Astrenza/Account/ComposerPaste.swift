import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Of a web page, as the words that go into the text, or of a file, which does not go there: it names the file and says
/// where it is.
enum CopiedAddress {
  case words(String)
  case file(URL)
}

/// What one thing that is pasted is for a post (docs/spec.md, "Pictures in a post"; decision 0014), as the names of its
/// kinds tell.
enum CopiedThing {
  /// Its words go into the text, and pictures that stand among them (a part of a web page) come with them.
  case text(isPage: Bool)
  /// What it is of is not among its kinds.
  case address(Task<CopiedAddress?, Never>)
  /// `hasWords`: a text came with it that is not just its address.
  case picture(UTType, hasWords: Bool)
  /// A video, a document, a folder: nothing a post can have.
  case other

  init(_ provider: NSItemProvider) {
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    let hasWords = provider.canLoadObject(ofClass: NSString.self)
    // The best kind stands first: a video may bring a picture of itself, and a picture that moves a video.
    let seen = types.first { $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) }
    if let seen, seen.conforms(to: .image) {
      // A picture an app made is first of all one of UIKit's own objects.
      let readable = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
      let picture = types.first { $0.conforms(to: .image) && readable.contains($0.identifier) } ?? seen
      // Other kinds of a text can be the picture itself, as with SVG, or the page around it.
      let isAlone = !types.contains { $0.conforms(to: .plainText) } || types.contains { $0.conforms(to: .url) }
      self = .picture(picture, hasWords: !isAlone)
    } else if seen != nil {
      self = .other
    } else if types.contains(where: { $0.conforms(to: .url) }) {
      self = .address(Self.address(of: provider))
    } else {
      self = hasWords ? .text(isPage: types.contains(.flatRTFD)) : .other
    }
  }

  /// The pictures of it, asked for at once, while it is what was copied last. They come as files, which are only mapped:
  /// one that calls itself a picture can be of any size. Nil: it is nothing a post can have.
  func pictures(from provider: NSItemProvider) -> @Sendable () async -> [ComposerPictures.Pick]? {
    switch self {
    case .text(isPage: false): return { [] }
    case .other: return { nil }
    case .picture(let type, _):
      let picture = Self.content(of: provider, as: type)
      return { [{ ComposerPictureSource.prepared(await picture()) }] }
    case .text(isPage: true):
      let page = Self.content(of: provider, as: .flatRTFD)
      return {
        Self.pictures(in: await page()).map { picture in { ComposerPictureSource.prepared(picture) } }
      }
    case .address(let address):
      return {
        switch await address.value {
        case .words: return []
        case .file(let url) where UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true:
          return [ComposerPictureSource.file(url)]
        default: return nil
        }
      }
    }
  }

  private static func address(of provider: NSItemProvider) -> Task<CopiedAddress?, Never> {
    let (url, words) = (object(of: provider, as: URL.self), object(of: provider, as: String.self))
    return Task {
      let url = await url()
      if let url, url.isFileURL { return .file(url) }
      return (await words() ?? url?.absoluteString).map { .words($0) }
    }
  }

  static func words(of provider: NSItemProvider) -> @Sendable () async -> String? {
    object(of: provider, as: String.self)
  }

  private static func object<Object: _ObjectiveCBridgeable & Sendable>(
    of provider: NSItemProvider, as type: Object.Type
  ) -> @Sendable () async -> Object? where Object._ObjectiveCType: NSItemProviderReading {
    let (object, load) = AsyncStream.makeStream(of: Object?.self)
    _ = provider.loadObject(ofClass: type) { found, _ in
      load.yield(found)
      load.finish()
    }
    return {
      for await found in object { return found }
      return nil
    }
  }

  private static func content(of provider: NSItemProvider, as type: UTType) -> @Sendable () async -> Data? {
    let (content, load) = AsyncStream.makeStream(of: Data?.self)
    _ = provider.loadFileRepresentation(for: type) { copy, _, _ in
      // The copy is deleted after this; what is mapped stays readable.
      load.yield(copy.flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) })
      load.finish()
    }
    return {
      for await data in content { return data }
      return nil
    }
  }

  /// Those that stand in a copied part of a web page or of a document, in their order. What is smaller than this on a side
  /// is an emoji or an icon.
  private static func pictures(in page: Data?, smallest: Int = 100) -> [Data] {
    // All of it is held in memory here.
    guard let page, page.count <= 64 << 20,
      let text = try? NSAttributedString(
        data: page, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
    else { return [] }
    var found: [Data] = []
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { attachment, _, _ in
      guard let file = (attachment as? NSTextAttachment)?.fileWrapper?.regularFileContents,
        let source = CGImageSourceCreateWithData(file as CFData, nil),
        let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int,
        min(width, height) >= smallest
      else { return }
      found.append(file)
    }
    return found
  }
}

/// At the end of the empty text, where it takes no room from anything, while a picture was copied and the post has none:
/// the system's own button, which reads what was copied at the tap alone and asks nothing. Before that the app only asks
/// whether there is a picture, which tells nobody anything.
struct ComposerPasteButton: View {
  let model: ComposerModel
  let clipboard: UIPasteboard
  let paste: ([NSItemProvider]) -> Void
  @State private var hasPicture = false
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    // The stack stays to look again.
    ZStack {
      if hasPicture, model.isOpen, !model.isPosting, model.text.isEmpty, !hasPictures {
        PasteButton(supportedContentTypes: [.item], payloadAction: paste)
          .labelStyle(.titleAndIcon)
          .buttonBorderShape(.capsule)
          .tint(.accentFill)
          // As the row of tools below it.
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .padding(.bottom, ComposerSheet.inset)
          .accessibilityIdentifier("composer.paste")
      }
    }
    .onChange(of: scenePhase, initial: true) { look() }
    .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in look() }
  }

  private var hasPictures: Bool { model.pictures.has(model.draft.id) || model.pictures.adding > 0 }

  private func look() {
    if scenePhase == .active { hasPicture = clipboard.hasImages }
  }
}
