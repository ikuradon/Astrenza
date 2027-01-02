import AstrenzaDesign
import SwiftUI
import TimelineSources

/// In the title's place when more than one account can post: what is written, and from whom, which a tap changes
/// (docs/spec.md, "The composer").
struct ComposerAccountPill: View {
  let model: ComposerModel
  let title: Text

  var body: some View {
    ComposerAccountMenu(model: model) {
      VStack(spacing: 0) {
        title.font(.role(.smallest)).foregroundStyle(.textSecondary)
        HStack(spacing: 4) {
          shownName.font(.role(.rowName)).foregroundStyle(Color.primary)
          Image(systemName: "chevron.up.chevron.down")
            .font(.role(.smallest).weight(.semibold))
            .foregroundStyle(.textSecondary)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 14)
      .frame(height: 44)
      .background(.control, in: .capsule)
      .contentShape(.capsule)
      // As the system's own bars.
      .grows(to: .control)
      .accessibilityElement()
      .accessibilityLabel("Post from")
    }
    .accessibilityValue(Text(verbatim: name))
    .accessibilityShowsLargeContentViewer {
      Label {
        Text(verbatim: name)
      } icon: {
        Image(systemName: "person.crop.circle")
      }
    }
    .accessibilityIdentifier("composer.account")
  }

  private var name: String { model.author.name }

  /// A key brings its own dots: one that has no room is a shorter one, and not cut with more of them behind.
  @ViewBuilder private var shownName: some View {
    if let name = model.author.ownName {
      Text(verbatim: name)
    } else {
      let key = model.writer.account
      let end = HomeKeyLabel.end(key)
      ViewThatFits(in: .horizontal) {
        ForEach([HomeKeyLabel.short(key), HomeKeyLabel.shortest(key), end, "…\(end.suffix(4))"], id: \.self) {
          Text(verbatim: $0)
        }
      }
    }
  }
}

/// Beside the text: who posts it. With more than one account that can, a tap has the menu of the pill at the top.
struct ComposerAvatar: View {
  let model: ComposerModel
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.avatarSize

  var body: some View {
    if model.author.choices.isEmpty {
      picture
    } else {
      ComposerAccountMenu(model: model) { picture.contentShape(.avatar) }
        // The pill says the same, and has the name.
        .accessibilityHidden(true)
    }
  }

  private var picture: some View {
    SheetAvatar(author: model.writer.account, profile: model.author.profile, size: size)
  }
}

/// The accounts that can post what is written.
private struct ComposerAccountMenu<Label: View>: View {
  let model: ComposerModel
  @ViewBuilder let label: Label
  @State private var drawn = AccountMenuPictures()

  var body: some View {
    let pictures = model.home.others?.pictures
    Menu {
      if pictures != nil {
        AccountChoice(
          title: "Post from", entries: model.author.choices, pictures: drawn.images,
          selection: Binding {
            model.writer.account
          } set: { account in
            if let account { Task { await model.write(as: account) } }
          })
      }
    } label: {
      label.opacity(model.author.isChanging ? 0.4 : 1).animation(.default.delay(0.3), value: model.author.isChanging)
        .overlay { TouchSign { _ in drawn.menuOpens() } }
    }
    .drawsPictures(drawn, of: model.author.choices, from: pictures)
    .menuStyle(.button)
    .buttonStyle(ComposerAccountButtonStyle())
    .disabled(!model.canChangeAccount)
  }
}

/// As large as its label. In a bar a menu of any other style takes taps on 36 points only, however high it is drawn.
private struct ComposerAccountButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? ButtonKind.pressed : 1)
  }
}
