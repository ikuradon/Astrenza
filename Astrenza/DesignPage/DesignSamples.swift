import AstrenzaDesign
import SwiftUI

/// Everything of `AstrenzaDesign` on one page, light and dark beside each other, to look at after a change of it
/// (docs/design-system.md). In the Debug app only, at the end of the relay diagnostics.
struct DesignSamples: View {
  @State private var size = SampleSize.usual
  @State private var isJapanese = false

  var body: some View {
    List {
      Section {
        Picker(selection: $size) {
          ForEach(SampleSize.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
        } label: {
          Text(verbatim: "Size")
        }
        .accessibilityIdentifier("design.size")
        Toggle(isOn: $isJapanese) { Text(verbatim: "Japanese") }.accessibilityIdentifier("design.japanese")
      } note: {
        Text(verbatim: says.text)
      }
      part("Letters") { LetterSamples() }
      part("Colours") { ColourSamples() }
      part("Distances, corners, taps") { MeasureSamples() }
      part("Lines and parts") { PartSamples(says: says) }
      part("Buttons") { ButtonSamples(says: says) }
      part("Banners") { BannerSamples(says: says) }
    }
    .listStyle(.plain)
    .navigationTitle(Text(verbatim: "Design"))
    .navigationBarTitleDisplayMode(.inline)
  }

  private var says: SampleWords { isJapanese ? .japanese : .english }

  private func part(_ title: String, @ViewBuilder _ samples: () -> some View) -> some View {
    Section {
      HStack(alignment: .top, spacing: 0) {
        samples().modifier(SampleColumn(scheme: .light, size: size.value))
        samples().modifier(SampleColumn(scheme: .dark, size: size.value))
      }
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .environment(\.sampleWords, says)
    } header: {
      Text(verbatim: title)
    }
  }
}

private enum SampleSize: String, CaseIterable {
  case usual = "Default"
  case large = "Large"
  case largest = "Largest"

  var value: DynamicTypeSize {
    switch self {
    case .usual: .large
    case .large: .xxxLarge
    case .largest: .accessibility3
    }
  }
}

/// Half the screen in one look, on the ground of a page.
private struct SampleColumn: ViewModifier {
  let scheme: ColorScheme
  let size: DynamicTypeSize

  func body(content: Content) -> some View {
    content
      .font(.body)
      .fixedSize(horizontal: false, vertical: true)
      .padding(Space.usual)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(uiColor: .systemBackground))
      .environment(\.colorScheme, scheme)
      .dynamicTypeSize(size)
  }
}

struct SampleWords {
  let name, text, short, problem, empty, load, reason, answer: String

  static let english = SampleWords(
    name: "Alice Example", text: "The moon rose over the harbour tonight.", short: "3 new posts",
    problem: "This is not a relay address.", empty: "No lists yet", load: "Load more", reason: "No relay answered.",
    answer: "Allow")
  static let japanese = SampleWords(
    name: "山田 太郎", text: "今夜は港の上に月がのぼりました。", short: "新しい投稿3件", problem: "リレーのアドレスではありません。",
    empty: "リストはまだありません", load: "さらに読み込む", reason: "応答したリレーがありません。", answer: "許可")
}

extension EnvironmentValues {
  @Entry var sampleWords = SampleWords.english
}
