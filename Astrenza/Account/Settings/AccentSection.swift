import AstrenzaDesign
import SwiftUI

/// The accent colour: five to choose, and above them how what it colours looks.
struct AccentSection: View {
  @Binding var accent: Accent

  var body: some View {
    Section("Accent colour") {
      sample
      VStack(spacing: Space.tight) {
        HStack(spacing: 0) { ForEach(Accent.allCases, id: \.self) { swatch($0).frame(maxWidth: .infinity) } }
        Text(accent.title).font(.role(.detail)).foregroundStyle(.textSecondary).accessibilityHidden(true)
      }
    }
  }

  /// A link, a reaction of one's own and a main button. They do nothing.
  private var sample: some View {
    HStack(spacing: Space.wide) {
      Text(verbatim: "#astrenza").font(.role(.postText)).foregroundStyle(.tint)
      Chip(isOwn: true) { Text(verbatim: "🌙 3").font(.role(.detail)) }
      Spacer(minLength: 0)
      Button("Follow") {}.buttonStyle(.main)
    }
    .lineLimit(1)
    .grows(to: .tool)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func swatch(_ choice: Accent) -> some View {
    Button {
      ButtonKind.quiet.feel()
      accent = choice
    } label: {
      Circle().fill(choice.fill.color)
        .overlay {
          if choice == accent { Image(systemName: "checkmark").font(.role(.control)).foregroundStyle(.white) }
        }
        .grows(to: .control)
        .frame(width: 32, height: 32)
        .padding(3)
        .overlay { if choice == accent { Circle().stroke(choice.fill.color, lineWidth: 2) } }
        .takesTaps(.usual)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(choice.title))
    .accessibilityAddTraits(choice == accent ? .isSelected : [])
    .accessibilityIdentifier("settings.accent.\(choice.rawValue)")
  }
}

extension Accent {
  var title: LocalizedStringResource {
    switch self {
    case .violet: LocalizedStringResource("Violet", comment: "An accent colour of the app")
    case .sea: LocalizedStringResource("Sea", comment: "An accent colour of the app: blue")
    case .forest: LocalizedStringResource("Forest", comment: "An accent colour of the app: green")
    case .sunset: LocalizedStringResource("Sunset", comment: "An accent colour of the app: orange")
    case .cherry: LocalizedStringResource("Cherry", comment: "An accent colour of the app: pink")
    }
  }
}
