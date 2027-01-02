import SwiftUI

/// A bar over the bottom of a screen: a sign, what there is to say, and under it what can be answered. It moves nothing
/// under it, and its words are whole.
public struct Banner<Sign: View, Words: View, Answers: View>: View {
  let sign: Sign
  let words: Words
  let answers: Answers
  let close: BannerCloseButton?

  public init(
    close: BannerCloseButton? = nil, @ViewBuilder words: () -> Words, @ViewBuilder sign: () -> Sign,
    @ViewBuilder answers: () -> Answers = { EmptyView() }
  ) {
    (self.close, self.words, self.sign, self.answers) = (close, words(), sign(), answers())
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Space.roomy) {
      HStack(alignment: close == nil ? .firstTextBaseline : .center, spacing: Space.usual) {
        Label {
          words
        } icon: {
          sign.accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        close
      }
      answers
    }
    .font(.role(.banner))
    .plate()
  }
}

extension Banner where Sign == Image, Words == Text, Answers == EmptyView {
  /// One that only says something.
  public init(_ text: String, systemImage: String) {
    self.init {
      Text(verbatim: text)
    } sign: {
      Image(systemName: systemImage)
    }
  }
}

/// The cross that puts a banner away.
public struct BannerCloseButton: View {
  let name: Text
  let identifier: String
  let action: () -> Void

  /// `name`: for those who do not see it.
  public init(_ name: Text, identifier: String, action: @escaping () -> Void) {
    (self.name, self.identifier, self.action) = (name, identifier, action)
  }

  public var body: some View {
    Button(action: action) {
      Image(systemName: "xmark").font(.role(.detailStrong)).takesTaps(.usual)
    }
    .buttonStyle(.sign)
    .foregroundStyle(.textSecondary)
    // The banner has its own edge, and stays as high as its words.
    .padding(.vertical, -Space.roomy)
    .padding(.trailing, -Space.roomy)
    .accessibilityLabel(name)
    .accessibilityIdentifier(identifier)
  }
}

/// A banner's answers beside each other, or below each other where two words would not fit, each as wide as the others:
/// their labels fill what they are given. Not `ViewThatFits`: two buttons of one width cut the longer title off where both
/// would just fit.
public struct BannerAnswers<Content: View>: View {
  let content: Content
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Space.roomy)) : AnyLayout(HStackLayout(spacing: Space.roomy))
    layout { content }.buttonStyle(.quiet(.capsule))
  }
}

/// What was just done, and the way back: one button beside the words, or under them for large text.
public struct UndoBanner: View {
  let words: Text
  let button: Text
  let undo: () -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// `button`: the word for "Undo".
  public init(_ words: Text, button: Text, undo: @escaping () -> Void) {
    (self.words, self.button, self.undo) = (words, button, undo)
  }

  public var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.roomy))
      : AnyLayout(HStackLayout(spacing: Space.wide))
    layout {
      words.frame(maxWidth: .infinity, alignment: .leading)
      Button(action: undo) { button.lineLimit(1) }
        .buttonStyle(.quiet(.capsule))
        .accessibilityIdentifier("undo")
    }
    .font(.role(.banner))
    .plate()
  }
}

extension View {
  /// A banner as wide as what is in it.
  public func plate() -> some View {
    padding(Space.banner).background(.thickMaterial, in: .rect(cornerRadius: Corner.panel))
  }

  /// Where a banner stands over a page: apart from the screen's edges and from the bar below.
  public func overPage() -> some View { padding(Space.overlay) }
}
