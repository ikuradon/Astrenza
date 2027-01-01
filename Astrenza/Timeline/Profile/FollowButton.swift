import NostrKit
import SwiftUI
import TimelineSources

/// The header's one button: follow on somebody's profile, edit on the account's own. Of one height in every state and
/// text size, so it never changes the header's.
struct ProfileHeaderButton: View {
  let person: PublicKey
  @Environment(\.accountWriter) private var writer

  var body: some View {
    if let writer, writer.account == person {
      Button(
        String(
          localized: "profile.edit", defaultValue: "Edit profile",
          comment: "On the own profile, at the right of the picture")
      ) { writer.editProfile() }
      .buttonStyle(ProfileButtonStyle(isProminent: false))
      .accessibilityLabel("Edit profile")
      .accessibilityIdentifier("profile.edit")
    } else {
      FollowButton(person: person)
    }
  }
}

private struct ProfileButtonStyle: ButtonStyle {
  let isProminent: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 14)
      .frame(height: 34)
      .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .background(isProminent ? AnyShapeStyle(.accentFill) : AnyShapeStyle(Color.gray.opacity(0.2)), in: .capsule)
      .opacity(configuration.isPressed ? 0.6 : 1)
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
      .fixedSize()
  }
}

/// Follows somebody, or no longer, after a question: on their profile, and beside them in a list of people.
struct FollowButton: View {
  let person: PublicKey
  @Environment(\.accountWriter) private var writer
  @State private var asks = false

  var body: some View {
    if let writer, writer.account != person {
      let follows = writer.activity.follows.contains(person)
      Button {
        if follows, writer.canWrite { asks = true } else { change(writer, to: true) }
      } label: {
        // Both words, so that the button keeps its width when it changes.
        ZStack {
          Text("Following").hidden()
          if writer.changingFollow == person {
            ProgressView().controlSize(.small)
          } else {
            Text(follows ? "Following" : "Follow")
          }
        }
      }
      .buttonStyle(ProfileButtonStyle(isProminent: !follows))
      .disabled(writer.changingFollow != nil)
      .accessibilityLabel(follows ? "Following" : "Follow")
      .accessibilityIdentifier("profile.follow")
      .confirmationDialog("Follow", isPresented: $asks, titleVisibility: .hidden) {
        Button("Unfollow", role: .destructive) { change(writer, to: false) }
      }
      .makesWay { asks = false }
    }
  }

  private func change(_ writer: AccountWriter, to follows: Bool) {
    Task { await writer.setFollowing(person, follows) }
  }
}
