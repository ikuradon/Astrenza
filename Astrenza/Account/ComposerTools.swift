import Compose
import PhotosUI
import SwiftUI
import TimelineSources

/// The row on the keyboard (docs/spec.md, "The composer"): what can be put into the post, and how long it is. While a name
/// or a hashtag is written, those found for it take its place, as high as it is.
struct ComposerToolBar: View {
  let model: ComposerModel
  let focus: FocusState<ComposerField?>.Binding
  @State private var isPicking = false
  @State private var picked: [PhotosPickerItem] = []
  /// A change of the text that waits for the text to get the keyboard.
  @State private var waiting: (() -> Void)?

  static let height: CGFloat = 48

  var body: some View {
    let question = ComposerSuggestions.Question(focus.wrappedValue == .warning ? nil : model.word)
    Group {
      if let found = model.suggestions.found(for: question) {
        ComposerSuggestionStrip(model: model, found: found, write: write)
      } else {
        tools
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: Self.height)
    .overlay(alignment: .top) { Divider() }
    .disabled(model.isPosting)
    .task(id: question) { await model.suggestions.look(for: question) }
    .onChange(of: focus.wrappedValue) { _, field in
      if field == .text { waiting?() }
      waiting = nil
    }
    // As it is stored: it is drawn again here anyway.
    .photosPicker(
      isPresented: $isPicking, selection: $picked, maxSelectionCount: max(1, model.pictures.room),
      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current
    )
    .onChange(of: picked) { _, items in
      guard !items.isEmpty else { return }
      picked = []
      Task { await model.addPictures(items.map { item in { await item.prepared() } }) }
    }
  }

  private var tools: some View {
    HStack(spacing: 4) {
      tool("Add pictures", symbol: "photo.on.rectangle", action: addPictures)
        .disabled(model.pictures.adding > 0 || model.pictures.room == 0)
        .accessibilityIdentifier("composer.addPictures")
      tool("Content warning", symbol: warningSymbol, action: toggleWarning)
        .accessibilityAddTraits(model.isCovered ? .isSelected : [])
        .accessibilityIdentifier("composer.warning")
      tool("Mention", symbol: "at") { write { model.begin(.person) } }
        .accessibilityIdentifier("composer.mention")
      tool("Hashtag", symbol: "number") { write { model.begin(.hashtag) } }
        .accessibilityIdentifier("composer.hashtag")
      Spacer(minLength: 8)
      ComposerLength(length: model.length)
    }
    .padding(.leading, 6)
    .padding(.trailing, 16)
    // As the system's own bars: a larger one would take the room to write.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  private func tool(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title, systemImage: symbol)
        .labelStyle(.iconOnly)
        .font(.title3)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
    }
    .accessibilityShowsLargeContentViewer()
  }

  private var warningSymbol: String { model.isCovered ? "exclamationmark.triangle.fill" : "exclamationmark.triangle" }

  private func addPictures() {
    #if DEBUG
      guard !FixturePictures.replacesPicker else {
        Task { await model.addPictures([FixturePictures.next()]) }
        return
      }
    #endif
    isPicking = true
  }

  /// The line for the reason takes the keyboard once it is there, and gives it back before it goes: without a field to
  /// write in the keyboard would leave.
  private func toggleWarning() {
    if model.isCovered {
      focus.wrappedValue = .text
      model.isCovered = false
    } else {
      model.isCovered = true
      Task { focus.wrappedValue = .warning }
    }
  }

  /// The text changes at its cursor only while it has the keyboard.
  private func write(_ change: @escaping () -> Void) {
    guard focus.wrappedValue != .text else { return change() }
    waiting = change
    focus.wrappedValue = .text
  }
}

/// How many characters there are, quietly; near the end of what fits, how many are left.
private struct ComposerLength: View {
  let length: PostDraft.Length

  var body: some View {
    Group {
      switch length {
      case .written(0): EmptyView()
      case .written(let count):
        Text(count, format: .number)
          .foregroundStyle(.secondary)
          .accessibilityLabel("\(count) characters")
      case .left(let count): Text("\(count) left")
      case .over(let count): Text("\(count) too many").foregroundStyle(.red)
      }
    }
    .font(.footnote.monospacedDigit())
    .lineLimit(1)
    .accessibilityIdentifier("composer.length")
  }
}

/// Above the text: why the post is covered until its reader wants to see it.
struct ComposerWarningField: View {
  @Bindable var model: ComposerModel
  let focus: FocusState<ComposerField?>.Binding

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Reason for the warning", text: $model.warning, prompt: Text("Reason (optional)"))
        .focused(focus, equals: .warning)
        .submitLabel(.next)
        .onSubmit { focus.wrappedValue = .text }
        .accessibilityIdentifier("composer.warning.reason")
    }
    .font(.subheadline)
    .disabled(model.isPosting)
    .padding(.vertical, 6)
    .overlay(alignment: .bottom) { Divider() }
  }
}

/// The people or the hashtags found for the word being written, to be put in its place with a tap.
private struct ComposerSuggestionStrip: View {
  let model: ComposerModel
  let found: ComposerSuggestions.Found
  let write: (@escaping () -> Void) -> Void

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        switch found {
        case .people(let people):
          ForEach(people) { person in
            cell {
              write { model.pick(person) }
            } label: {
              SheetAvatar(author: person.id, profile: person.profile, size: 32)
              HomePersonLines(person: person.id, profile: person.profile, picturesReady: 0, verdict: nil)
            }
          }
        case .hashtags(let hashtags):
          ForEach(hashtags, id: \.self) { hashtag in
            cell {
              write { model.pick(hashtag: hashtag) }
            } label: {
              Text(verbatim: "#\(hashtag)").lineLimit(1)
            }
          }
        }
      }
    }
    .scrollIndicators(.hidden)
    // The names beside each other are to be read at a glance, in a row that does not grow.
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .accessibilityIdentifier("composer.suggestions")
  }

  private func cell(
    pick: @escaping () -> Void, @ViewBuilder label: () -> some View
  ) -> some View {
    Button(action: pick) {
      UpToWidth(220) { HStack(spacing: 8, content: label) }
        .padding(.horizontal, 12)
        .frame(height: ComposerToolBar.height)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .overlay(alignment: .trailing) { Divider().padding(.vertical, 10) }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("composer.suggestion")
  }
}
