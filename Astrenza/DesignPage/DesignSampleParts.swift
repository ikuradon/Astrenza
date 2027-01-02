import AstrenzaDesign
import SwiftUI

/// Every kind of text, with the points it has at the default size.
struct LetterSamples: View {
  @Environment(\.sampleWords) private var says

  var body: some View {
    VStack(alignment: .leading, spacing: Space.usual) {
      ForEach(Letters.allCases, id: \.self) { letters in
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: letters == .key ? "npub1qq…wxyz" : says.name).font(.role(letters)).lineLimit(1)
          Text(verbatim: "\(letters.rawValue) \(Int(letters.size))")
            .font(.role(.smallest)).foregroundStyle(.textSecondary)
        }
      }
    }
  }
}

/// A word, a sign and a fill of every meaning, then the greys.
struct ColourSamples: View {
  @Environment(\.sampleWords) private var says

  var body: some View {
    VStack(alignment: .leading, spacing: Space.usual) {
      ForEach(Meaning.allCases, id: \.self) { meaning in
        HStack(spacing: Space.small) {
          Image(systemName: "circle.fill").foregroundStyle(meaning.sign.color)
          Text(verbatim: meaning.rawValue).foregroundStyle(meaning.text.color)
          Text(verbatim: says.answer).foregroundStyle(.white)
            .padding(.horizontal, Space.small).background(meaning.fill.color, in: .rect(cornerRadius: Corner.small))
        }
        .font(.role(.detail))
      }
      HStack(spacing: Space.small) {
        Image(systemName: "heart.fill").foregroundStyle(.likeSign)
        Text(verbatim: "like").foregroundStyle(.likeText)
      }
      .font(.role(.detail))
      Text(verbatim: "textSecondary").font(.role(.detail)).foregroundStyle(.textSecondary)
      ForEach(Accent.allCases, id: \.self) { accent in
        HStack(spacing: Space.small) {
          Text(verbatim: accent.rawValue).foregroundStyle(accent.words.color)
          Text(verbatim: says.answer).foregroundStyle(.white)
            .padding(.horizontal, Space.small).background(accent.fill.color, in: .rect(cornerRadius: Corner.small))
        }
        .font(.role(.detail))
      }
      ground("control", .control)
      ground("surface", .surface)
      ground("standIn", .standIn)
      ground("ownMark", AnyShapeStyle.ownMark)
      ground("overPicture", .overPicture, isWhite: true)
    }
  }

  private func ground(_ name: String, _ style: some ShapeStyle, isWhite: Bool = false) -> some View {
    Text(verbatim: name).font(.role(.detail)).foregroundStyle(isWhite ? Color.white : .primary)
      .padding(Space.small)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(style, in: .rect(cornerRadius: Corner.card))
  }
}

struct MeasureSamples: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Space.usual) {
      ForEach(Space.all, id: \.self) { space in
        HStack(spacing: Space.usual) {
          Rectangle().fill(.tint).frame(width: space, height: 12)
          Text(verbatim: "\(Int(space))").font(.role(.note))
        }
      }
      HStack(spacing: Space.usual) {
        ForEach(Corner.all, id: \.self) { corner in
          RoundedRectangle(cornerRadius: corner).fill(.control)
            .overlay { Text(verbatim: "\(Int(corner))").font(.role(.smallest)) }
            .frame(width: 36, height: 36)
        }
      }
      HStack(spacing: Space.usual) {
        ForEach(AvatarForm.allCases, id: \.self) { form in
          AvatarShape(form).fill(.control)
            .overlay { Text(verbatim: form.rawValue).font(.role(.smallest)) }
            .frame(width: AvatarSize.large, height: AvatarSize.large)
        }
      }
      HStack(spacing: Space.usual) {
        ForEach(Tap.allCases, id: \.self) { tap in
          Rectangle().stroke(.border)
            .overlay { Text(verbatim: "\(Int(tap.side))").font(.role(.smallest)) }
            .frame(width: tap.side, height: tap.side)
        }
      }
    }
  }
}

struct PartSamples: View {
  let says: SampleWords

  var body: some View {
    VStack(alignment: .leading, spacing: Space.wide) {
      ProblemLine(Text(verbatim: says.problem))
      ProblemLine(Text(verbatim: says.problem), kind: .refused, letters: .detail)
      ProblemLine(Text(verbatim: says.problem), kind: .notSent, letters: .detail)
      EmptyLine(Text(verbatim: says.empty))
      HStack(spacing: Space.small) {
        Chip { Text(verbatim: "🌙 3").font(.role(.detail)) }
        Chip(isOwn: true) { Text(verbatim: "🌙 4").font(.role(.detail)) }
        LoadSign(Text(verbatim: says.load)) {}
      }
      Card {
        VStack(alignment: .leading, spacing: Space.tight) {
          Text(verbatim: says.name).font(.role(.rowName))
          Text(verbatim: says.text).font(.role(.quotedText))
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      LoadRow(Text(verbatim: says.load), height: 52) { Image(systemName: "arrow.down.circle") }
      LoadRow(Text(verbatim: says.load), note: Text(verbatim: says.reason), height: 52) {
        Image(systemName: "arrow.clockwise")
      }
      FloatingPill { Text(verbatim: says.short) }.frame(maxWidth: .infinity)
    }
  }
}

/// The four kinds, each in the forms it is used in, and off.
struct ButtonSamples: View {
  let says: SampleWords

  var body: some View {
    VStack(alignment: .leading, spacing: Space.wide) {
      ForEach([false, true], id: \.self) { isOff in
        VStack(alignment: .leading, spacing: Space.usual) {
          HStack(spacing: Space.usual) {
            words(.main)
            words(.quiet(.capsule))
          }
          HStack(spacing: Space.usual) {
            words(.quiet(.capsule, isChosen: true))
            words(.quiet(.capsule), role: .destructive)
          }
          HStack(spacing: Space.usual) {
            words(.quiet)
            words(.quiet, role: .destructive)
          }
          words(.main(.wide))
          words(.quiet(.wide))
          HStack(spacing: Space.usual) {
            sign(.main(.floating))
            sign(.main(.round))
            sign(.quiet(.round))
            sign(.sign(.round))
          }
          HStack(spacing: Space.usual) {
            sign(.sign)
            Button(action: {}, label: { Text(verbatim: says.answer) }).buttonStyle(.sign(.capsule))
          }
        }
        .disabled(isOff)
      }
    }
    .lineLimit(1)
  }

  private func words(_ style: KindButtonStyle, role: ButtonRole? = nil) -> some View {
    Button(role: role, action: {}, label: { Text(verbatim: says.answer) }).buttonStyle(style)
  }

  private func sign(_ style: KindButtonStyle) -> some View {
    Button(action: {}, label: { Image(systemName: "square.and.pencil") }).buttonStyle(style)
  }
}

struct BannerSamples: View {
  let says: SampleWords

  var body: some View {
    VStack(alignment: .leading, spacing: Space.wide) {
      Banner(says.reason, systemImage: "exclamationmark.triangle")
      Banner(close: BannerCloseButton(Text(verbatim: "x"), identifier: "design.close") {}) {
        Text(verbatim: says.text)
      } sign: {
        Image(systemName: "info.circle")
      }
      Banner {
        Text(verbatim: says.text)
      } sign: {
        Image(systemName: "key")
      } answers: {
        BannerAnswers {
          Button {
          } label: {
            Text(verbatim: says.answer).frame(maxWidth: .infinity)
          }
        }
      }
      UndoBanner(Text(verbatim: says.text), button: Text(verbatim: says.answer)) {}
    }
  }
}
