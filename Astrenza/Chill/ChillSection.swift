import AstrenzaDesign
import SwiftUI

/// What is chosen for chill mode on the hidden page: what stands on a scene. Nothing does until somebody says so.
struct ChillTaste: Equatable, Sendable {
  var hasClock = false
  var hasPosts = false

  static let key = "chillTaste"

  init() {}

  /// As it is kept: the names of what is on.
  init(names: [String]) { (hasClock, hasPosts) = (names.contains("clock"), names.contains("posts")) }

  var names: [String] { (hasClock ? ["clock"] : []) + (hasPosts ? ["posts"] : []) }
}

/// Its place on "The far side of the moon": the scenes to start, and what may stand on them.
struct ChillSection: View {
  @Bindable var farSide: FarSide
  let start: (ChillKind) -> Void
  @State private var pictures: [String: CGImage] = [:]
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    Section {
      scenes
      Toggle("Clock", isOn: $farSide.chill.hasClock).accessibilityIdentifier("chill.clock")
      Toggle("Posts drift by", isOn: $farSide.chill.hasPosts).accessibilityIdentifier("chill.posts")
    } header: {
      Text("Chill")
    } note: {
      Text(
        """
        Fills the screen until a tap, and grows dimmer after ten minutes. The screen stays on meanwhile, but not in Low \
        Power Mode or with less than a fifth of the battery left. The posts are some of those in Home. None of them \
        counts as read.
        """)
    }
    .task {
      for kind in ChillKind.all where pictures[kind.name] == nil {
        pictures[kind.name] = await Task.detached(priority: .utility) { ChillStage.little(kind) }.value
      }
    }
  }

  /// Side by side, or one below the other for large text.
  private var scenes: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
    return layout {
      ForEach(ChillKind.all) { kind in
        Button {
          start(kind)
        } label: {
          label(of: kind).foregroundStyle(Color.primary).contentShape(.rect)
        }
        // Each its own button in the row.
        .buttonStyle(.borderless)
        .accessibilityIdentifier("chill.\(kind.name)")
      }
    }
    .padding(.vertical, 6)
    // The line under them begins where the others do.
    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
  }

  @ViewBuilder private func label(of kind: ChillKind) -> some View {
    if size.isAccessibilitySize {
      HStack(spacing: 12) {
        picture(of: kind).frame(width: 96)
        Text(kind.title).frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      VStack(spacing: 6) {
        picture(of: kind)
        Text(kind.title).font(.footnote).multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
    }
  }

  private func picture(of kind: ChillKind) -> some View {
    let part = ChillStage.littleSize
    return Color(red: 0.06, green: 0.05, blue: 0.1)
      .aspectRatio(CGFloat(part.width) / CGFloat(part.height), contentMode: .fit)
      .overlay {
        if let picture = pictures[kind.name] {
          Image(decorative: picture, scale: 1).resizable().interpolation(.none)
        }
      }
      .clipShape(.rect(cornerRadius: 8))
  }
}
