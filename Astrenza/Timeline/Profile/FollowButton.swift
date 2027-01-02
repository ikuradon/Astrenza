import AstrenzaDesign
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
      .headerButton(.quiet(.capsule))
      .accessibilityLabel("Edit profile")
      .accessibilityIdentifier("profile.edit")
    } else {
      FollowButton(person: person)
    }
  }
}

extension View {
  fileprivate func headerButton(_ style: KindButtonStyle) -> some View {
    buttonStyle(style)
      .lineLimit(1)
      .grows(to: .control)
      .fixedSize()
      .frame(height: ButtonSize.capsule)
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
      .headerButton(follows ? .quiet(.capsule) : .main)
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
