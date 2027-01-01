import SwiftUI

/// The label of a row that loads, or says why it does not: a sign, what a tap does, and a line for the reason. As high
/// as its list says, whatever it says, so a tap and the end of a load move nothing.
public struct LoadRow<Sign: View>: View {
  let title: Text
  let note: Text?
  let height: CGFloat
  let takesTap: Bool
  let sign: Sign

  /// `takesTap`: a row that only says something is grey.
  public init(
    _ title: Text, note: Text? = nil, height: CGFloat, takesTap: Bool = true, @ViewBuilder sign: () -> Sign
  ) {
    (self.title, self.note, self.height, self.takesTap, self.sign) = (title, note, height, takesTap, sign())
  }

  public var body: some View {
    VStack(spacing: Space.hair) {
      HStack(spacing: Space.small) {
        sign
        title
      }
      .font(.role(.rowAction))
      .foregroundStyle(takesTap ? AnyShapeStyle(.tint) : AnyShapeStyle(.textSecondary))
      .shrinks(.rowAction)
      // A blank line keeps the reason's place.
      (note ?? Text(verbatim: " "))
        .font(.role(.note))
        .foregroundStyle(.textSecondary)
        .shrinks(.note)
    }
    .lineLimit(1)
    .padding(.horizontal, Space.wide)
    .frame(maxWidth: .infinity)
    .frame(height: height)
    .contentShape(.rect)
  }
}

/// The arrow that loads one thing on mobile data: a preview, a quoted post. It takes taps on `Tap.least` each way and
/// makes a line of text no higher, which it stands in.
public struct LoadSign: View {
  /// Its width, which the text beside it keeps free.
  public static let side = Tap.least.side

  let isLoading: Bool
  let name: Text
  let action: () -> Void

  public init(_ name: Text, isLoading: Bool = false, action: @escaping () -> Void) {
    (self.name, self.isLoading, self.action) = (name, isLoading, action)
  }

  public var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.down.circle")
        .frame(width: Self.side, height: Self.side)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .opacity(isLoading ? 0 : 1)
    .disabled(isLoading)
    .overlay { if isLoading { ProgressView() } }
    .accessibilityLabel(name)
    .padding(.vertical, -Space.usual)
  }
}
