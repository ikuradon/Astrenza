import Store
import SwiftUI

/// Where the button for a new post leads besides the empty one a tap opens (docs/spec.md, "The compose button"), from the
/// top of its fan on.
enum ComposeWay: String, CaseIterable {
  case photos, camera, drafts, lastDraft

  var title: LocalizedStringResource {
    switch self {
    case .photos: LocalizedStringResource("Photos", comment: "The button for a new post: begins one with pictures")
    case .camera: LocalizedStringResource("Camera", comment: "The button for a new post: begins one with a photo")
    case .drafts: "Drafts"
    case .lastDraft: LocalizedStringResource("Last draft", comment: "The button for a new post: the draft written last")
    }
  }

  var symbol: String {
    switch self {
    case .photos: "photo.on.rectangle"
    case .camera: "camera"
    case .drafts: "tray.full"
    case .lastDraft: "clock.arrow.circlepath"
    }
  }
}

extension AccountWriter {
  /// Those that lead somewhere now; none on a read-only account.
  var composeWays: [ComposeWay] {
    guard canWrite else { return [] }
    return ComposeWay.allCases.filter { way in
      switch way {
      case .photos: true
      case .camera: ComposerPictureSource.hasCamera
      case .drafts, .lastDraft: fan.lastDraft != nil
      }
    }
  }

  func readLastDraft() async {
    let list = ComposerDraftList(writer: self)
    await list.read()
    if !Task.isCancelled { fan.lastDraft = list.entries.first?.place }
  }

  func compose(by way: ComposeWay) {
    switch way {
    case .photos: compose(at: .newPost, from: .photos)
    case .camera: compose(at: .newPost, from: .camera)
    case .drafts: fan.isShowingDrafts = true
    case .lastDraft: if let place = fan.lastDraft { compose(at: place) }
    }
  }
}

/// The ways as entries of a menu, or as VoiceOver's actions.
struct ComposeWayButtons: View {
  let writer: AccountWriter

  var body: some View {
    ForEach(writer.composeWays, id: \.self) { way in
      Button(way.title, systemImage: way.symbol) { writer.compose(by: way) }
    }
  }
}

/// Over the account's tabs: the fan while a finger has it open, and the list of drafts it leads to.
struct ComposeWaysPresentation: ViewModifier {
  let writer: AccountWriter
  /// The draft that was tapped in the list, for when that has closed.
  @State private var tapped: DraftPlace?

  func body(content: Content) -> some View {
    content
      .overlay { ComposeFanView(fan: writer.fan) }
      .sheet(isPresented: Bindable(writer.fan).isShowingDrafts, onDismiss: listClosed) {
        AllDrafts(writer: writer) { place in
          tapped = place
          writer.fan.isShowingDrafts = false
        }
      }
      // Read before a finger asks: a button that comes late would push the others from under it. Not while a composer is
      // open, which saves at every pause in the writing.
      .task(id: writer.composing == nil ? writer.drafts.saves : nil, priority: .utility) {
        if writer.composing == nil { await writer.readLastDraft() }
      }
  }

  private func listClosed() {
    writer.sheetClosed()
    guard let place = tapped else { return }
    tapped = nil
    writer.compose(at: place)
  }
}

private struct AllDrafts: View {
  @State private var list: ComposerDraftList
  let open: (DraftPlace) -> Void

  init(writer: AccountWriter, open: @escaping (DraftPlace) -> Void) {
    self.open = open
    _list = State(initialValue: ComposerDraftList(writer: writer))
  }

  var body: some View { ComposerDraftsView(list: list, open: open) }
}
