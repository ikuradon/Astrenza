import Compose
import HomeTimeline
import NostrKit
import SwiftUI

/// The picture of who a conversation is with; of a group the first two people's, one over the other.
struct MessageAvatar: View {
  let conversation: Conversation
  let account: PublicKey
  let people: MessagePeople
  let size: CGFloat

  var body: some View {
    let shown = conversation.people.isEmpty ? [account] : Array(conversation.people.prefix(2))
    ZStack {
      if shown.count > 1 {
        picture(of: shown[1], size: size * 0.68).frame(width: size, height: size, alignment: .topTrailing)
        picture(of: shown[0], size: size * 0.68)
          .padding(1.5)
          .background(.background, in: .circle)
          .frame(width: size, height: size, alignment: .bottomLeading)
      } else if let person = shown.first {
        picture(of: person, size: size)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .task(id: conversation) { people.show(shown) }
  }

  private func picture(of person: PublicKey, size: CGFloat) -> some View {
    let profile = people.profiles[person]
    return HomeAvatarCircle(
      author: person, profile: HomeProfile(name: profile?.name, picture: nil), picturesReady: 0, size: size
    )
    .overlay {
      if let picture = profile?.picture.flatMap({ people.pictures.loaded[$0] }) {
        Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
      }
    }
    .clipShape(Circle())
  }
}
