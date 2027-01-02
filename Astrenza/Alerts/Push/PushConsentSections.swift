import AlertCore
import AstrenzaDesign
import PushCore
import SwiftUI

/// What a push server may only do once the user agreed to what whoever runs it learns by that (docs/spec.md, "Push
/// servers"): each has its own switch, off until it is tapped, with all of it beside it.
struct PushConsentSections: View {
  let place: PushServers.Place
  let offer: PushOffer
  let app: AppModel

  private var push: PushServers { app.alerts.push }
  private var canSign: Bool { app.pushSigning(of: place.account) == .signs }

  var body: some View {
    if offer.offersMessages {
      Section {
        Toggle("Announce messages", isOn: isAgreed(to: .message))
          .disabled(!canSign)
          .accessibilityIdentifier("push.messages")
      } note: {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            """
            The notification only says “New message”. For that the server gets your messages, which it cannot open, and \
            whoever runs it learns that somebody writes to you, and when. Nobody but you can see who wrote them, so \
            those of strangers, of people you muted and your own from another device come too.
            """)
          Text(
            """
            So that those you write on this iPhone do not ring here, Astrenza tells the server which ones are yours, and \
            whoever runs it learns from that when you write.
            """
          )
          .accessibilityIdentifier("push.ownMessages")
          if !offer.seesMessages {
            Text("It watches none of the relays your messages come to, so little or nothing may come.")
              .accessibilityIdentifier("push.noMessageRelay")
          }
        }
      }
    }
    if offer.offersPosts {
      Section {
        Toggle("Announce new posts of people you chose", isOn: isAgreed(to: .post))
          .disabled(!canSign)
          .accessibilityIdentifier("push.posts")
      } note: {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            """
            For that the server gets the list of them, and whoever runs it learns whose posts you want to hear of. The \
            relays it asks learn that somebody at this server does. You choose people with “Notify me of new posts” in \
            the menu of their profile.
            """)
          if let taken = offer.peopleTaken {
            Text(
              """
              This server takes \(taken) of them at most: whoever you chose first. Astrenza looks for new posts of \
              the others itself.
              """
            )
            .accessibilityIdentifier("push.peopleTaken")
          }
        }
      }
    }
  }

  /// The server hears of it when the account signs, with "Turn on" or "Save".
  private func isAgreed(to kind: AlertKind) -> Binding<Bool> {
    Binding(
      get: { push.isSwitchedOn(kind, at: place) },
      set: { isAgreed in
        push.agree(to: kind, isAgreed, at: place)
        // Who wants it from here wants it at all.
        if isAgreed, kind == .message { app.alerts.change(place.account) { $0.kinds.insert(.message) } }
      })
  }
}
