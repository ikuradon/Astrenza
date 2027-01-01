import SwiftUI

/// A bar over the bottom of a screen: a sign, what there is to say, and under it what can be answered. It moves nothing
/// under it, and its words are whole.
public struct Banner<Sign: View, Words: View, Answers: View>: View {
  let sign: Sign
  let words: Words
  let answers: Answers
  let close: BannerClose?

  public init(
    close: BannerClose? = nil, @ViewBuilder words: () -> Words, @ViewBuilder sign: () -> Sign,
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
          sign
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let close { BannerCloseButton(close: close) }
      }
      answers
    }
    .font(.role(.banner))
    .bannerGround()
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

/// The cross that puts a banner away, with its name for those who do not see it.
public struct BannerClose {
  let name: Text
  let identifier: String
  let action: () -> Void

  public init(_ name: Text, identifier: String, action: @escaping () -> Void) {
    (self.name, self.identifier, self.action) = (name, identifier, action)
  }
}

private struct BannerCloseButton: View {
  let close: BannerClose

  var body: some View {
    Button(action: close.action) {
      Image(systemName: "xmark").font(.role(.detailStrong)).takesTaps(.usual)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.textSecondary)
    // The banner has its own edge, and stays as high as its words.
    .padding(.vertical, -Space.roomy)
    .padding(.trailing, -Space.roomy)
    .accessibilityLabel(close.name)
    .accessibilityIdentifier(close.identifier)
  }
}

/// A banner's answers beside each other, or below each other where two words would not fit. Not `ViewThatFits`: two
/// buttons of one width cut the longer title off where both would just fit.
public struct BannerAnswers<Content: View>: View {
  let content: Content
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Space.roomy)) : AnyLayout(HStackLayout(spacing: Space.roomy))
    layout { content }
  }
}

extension View {
  /// The plate of a banner, for one with parts of its own.
  public func bannerGround() -> some View {
    padding(Space.banner)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.thickMaterial, in: .rect(cornerRadius: Corner.panel))
  }

  /// Where a banner stands over a page: apart from the screen's edges and from the bar below.
  public func overPage() -> some View { padding(Space.overlay) }
}
