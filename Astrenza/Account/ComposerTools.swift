import AstrenzaDesign
import Compose
import NostrKit
import Resolvers
import Store
import SwiftUI
import TimelineSources

/// The row on the keyboard (docs/spec.md, "The composer"): what can be put into the post, how long it is, and everything
/// else in a menu. While a name, a hashtag or an emoji is written, those found for it take its place, as high as it is,
/// and so do the styles for the letters that are selected.
struct ComposerToolBar: View {
  let model: ComposerModel
  let focus: FocusState<ComposerField?>.Binding
  let editor: ComposerEditor
  /// Where pictures are picked from once the draft is here, without a tap.
  @Binding var source: ComposerPictureSource?
  /// Goes on with another draft; nil: the composer is there for one reply.
  let openDraft: ((DraftPlace) -> Void)?
  /// Where pictures are being picked.
  @State private var picking: ComposerPictureSource?
  @State private var isChoosingEmoji = false
  @State private var isChoosingLetters = false
  /// The word the styles are shown on.
  @State private var lastSample: String?
  /// When letters were last given another style.
  @State private var lettersChanged: ContinuousClock.Instant?
  /// Counts how often the emoji took the keyboard's place.
  @State private var panels = 0
  /// The one chosen in the sheet, which has the keyboard until it has closed.
  @State private var chosen: ReactionEmoji?
  /// A change of the text that waits for the text to get the keyboard.
  @State private var waiting: (() -> Void)?
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.pictureRoute) private var route

  static let height: CGFloat = 48

  var body: some View {
    let question = ComposerSuggestions.Question(focus.wrappedValue == .warning ? nil : model.word)
    let sample = focus.wrappedValue == .warning ? nil : model.letterSample
    Group {
      if let found = model.author.suggestions.found(for: question) {
        ComposerSuggestionStrip(model: model, found: found, write: write)
      } else if isChoosingLetters, let sample = sample ?? lastSample {
        ComposerLetterStrip(model: model, sample: sample) {
          lettersChanged = .now
          write($0)
        } close: {
          isChoosingLetters = false
        }
      } else {
        tools(hasLetters: sample != nil)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: Self.height)
    .overlay(alignment: .top) { Divider() }
    .disabled(!model.isOpen || model.isPosting)
    .task(id: question) { await model.author.suggestions.look(for: question) }
    .onChange(of: focus.wrappedValue) { _, field in
      if field == .text { waiting?() } else { editor.showLetters() }
      waiting = nil
    }
    .task(id: sample) {
      if let sample {
        lastSample = sample
        return
      }
      // The selection is gone for a moment whenever its letters change, and for a longer one on a busy phone.
      let comesBack = lettersChanged.map { $0 + .seconds(2) > .now } ?? false
      do { try await Task.sleep(for: comesBack ? .seconds(2) : .milliseconds(300)) } catch { return }
      isChoosingLetters = false
    }
    // The keyboard of the other side is of another height.
    .onChange(of: verticalSizeClass) { editor.showLetters() }
    .tapFeedback(panels, ofButton: false)
    .onChange(of: model.isOpen, initial: true) {
      guard model.isOpen, let wanted = source else { return }
      source = nil
      if canAddPictures { pick(wanted) } else { model.refuse(.tooManyPictures) }
    }
    .picksPictures(for: model, from: $picking)
    .sheet(isPresented: $isChoosingEmoji, onDismiss: writeChosen) {
      EmojiPicker(
        emoji: model.writer.emoji, activity: model.writer.activity, post: nil, petnames: model.home.petnames.names
      ) { emoji in
        chosen = emoji
        isChoosingEmoji = false
      }
    }
  }

  private func tools(hasLetters: Bool) -> some View {
    HStack(spacing: 0) {
      tool("Add pictures", symbol: "photo.on.rectangle") { pick(.photos) }
        .disabled(!canAddPictures)
        .accessibilityIdentifier("composer.addPictures")
      HoldButton {
        isChoosingEmoji = true
      } hold: {
        showEmoji()
      } label: {
        ComposerToolLabel(title: "Emoji", symbol: "face.smiling")
      }
      .accessibilityAction(named: Text("Emoji in place of the keyboard"), showEmoji)
      .accessibilityIdentifier("composer.emoji")
      tool("Content warning", symbol: warningSymbol, action: toggleWarning)
        .accessibilityAddTraits(model.isCovered ? .isSelected : [])
        .accessibilityIdentifier("composer.warning")
      tool("Mention", symbol: "at") { write { model.begin(.person) } }
        .accessibilityIdentifier("composer.mention")
      tool("Hashtag", symbol: "number") { write { model.begin(.hashtag) } }
        .accessibilityIdentifier("composer.hashtag")
      if verticalSizeClass == .compact {
        ComposerPeopleLine(model: model)
          .padding(.horizontal, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .layoutPriority(-1)
      } else {
        Spacer(minLength: 4).layoutPriority(-1)
      }
      if hasLetters {
        // The count is back with the end of the selection.
        tool("Styles of letters", symbol: "textformat") { isChoosingLetters = true }
          .accessibilityIdentifier("composer.letters")
      } else {
        ComposerLength(length: model.length).fixedSize()
      }
      // At the count, away from the avatar and its menu: a thumb would hit the wrong one of the two there.
      tool("Add a post", symbol: "plus.circle") { model.addPost() }
        .disabled(!model.canAddPost)
        .accessibilityIdentifier("composer.addPost")
      ComposerMenu(
        model: model, canAddPictures: canAddPictures, pick: pick, paste: editor.paste, openDraft: openDraft)
    }
    .padding(.horizontal, 6)
    // As the system's own bars: a larger one would take the room to write.
    .grows(to: .tool)
  }

  private func tool(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { ComposerToolLabel(title: title, symbol: symbol) }
      .buttonStyle(.quiet(.inLine))
      .accessibilityShowsLargeContentViewer()
  }

  private func showEmoji() {
    panels += 1
    write { editor.showEmoji(for: model, pictures: route) }
  }

  private var canAddPictures: Bool { model.pictures.adding == 0 && model.pictures.room(in: model.draft.id) > 0 }

  private func pick(_ source: ComposerPictureSource) {
    #if DEBUG
      guard !FixturePictures.replacesPicker else {
        Task { await model.addPictures([FixturePictures.next()]) }
        return
      }
    #endif
    picking = source
  }

  private func writeChosen() {
    guard let emoji = chosen else { return }
    chosen = nil
    write { model.insert(emoji) }
  }

  private var warningSymbol: String { model.isCovered ? "eye.slash.fill" : "eye.slash" }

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

/// A tool that does something else when it is held. No large picture of it comes then, as of the others.
private struct HoldButton<Label: View>: View {
  let tap: () -> Void
  let hold: () -> Void
  @ViewBuilder let label: Label
  /// The finger that is lifted next held it already.
  @State private var isHeld = false

  var body: some View {
    Button {
      guard !isHeld else {
        isHeld = false
        return
      }
      ButtonKind.quiet.feel()
      tap()
    } label: {
      label
    }
    .buttonStyle(
      HoldButtonStyle { isDown in
        guard isDown else { return }
        isHeld = false
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        isHeld = true
        hold()
      })
  }
}

private struct HoldButtonStyle: ButtonStyle {
  let pressed: (Bool) async -> Void
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(.tint)
      .opacity(configuration.isPressed ? ButtonKind.pressed : isEnabled ? 1 : ButtonKind.off)
      .task(id: configuration.isPressed) { await pressed(configuration.isPressed) }
  }
}

/// How a tool stands in the row. Beside a long count on a narrow phone they stand closer together.
struct ComposerToolLabel: View {
  let title: LocalizedStringKey
  let symbol: String

  var body: some View {
    Label(title, systemImage: symbol)
      .labelStyle(.iconOnly)
      .font(.title3)
      .frame(minWidth: 34, maxWidth: 44, minHeight: 44)
      .contentShape(.rect)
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
          .foregroundStyle(.textSecondary)
          .accessibilityLabel("\(count) characters")
      case .left(let count): Text("\(count) left")
      case .over(let count): Text("\(count) too many").foregroundStyle(.errorText)
      }
    }
    .font(.role(.detail).monospacedDigit())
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
      Image(systemName: "eye.slash").foregroundStyle(.textSecondary).accessibilityHidden(true)
      TextField("Reason for the warning", text: $model.warning, prompt: Text("Reason (optional)"))
        .focused(focus, equals: .warning)
        .submitLabel(.next)
        .onSubmit { focus.wrappedValue = .text }
        .accessibilityIdentifier("composer.warning.reason")
    }
    .font(.role(.rowText))
    .disabled(model.isPosting)
    .padding(.vertical, 6)
    .overlay(alignment: .bottom) { Divider() }
  }
}

/// The people, the hashtags or the emoji found for the word being written, to be put in its place with a tap.
private struct ComposerSuggestionStrip: View {
  let model: ComposerModel
  let found: ComposerSuggestions.Found
  let write: (@escaping () -> Void) -> Void
  @State private var pictures = AccountPictures()
  @Environment(\.pictureRoute) private var route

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
        case .emoji(let emoji):
          ForEach(emoji) { emoji in
            cell {
              write { model.pick(emoji) }
            } label: {
              ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: true)
              if let custom = emoji.custom, custom.person == nil {
                Text(verbatim: ":\(custom.shortcode):").lineLimit(1)
              }
            }
            .accessibilityLabel(emoji.spoken)
            .task(id: emoji) { load(emoji) }
          }
        }
      }
    }
    .scrollIndicators(.hidden)
    // The names beside each other are to be read at a glance, in a row that does not grow.
    .grows(to: .control)
    .accessibilityIdentifier("composer.suggestions")
  }

  private func load(_ emoji: ReactionEmoji) {
    guard let custom = emoji.custom else { return }
    pictures.load([custom], by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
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
