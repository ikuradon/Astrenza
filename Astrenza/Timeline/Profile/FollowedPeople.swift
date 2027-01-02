import NostrKit
import Observation
import SwiftUI
import TimelineSources

/// The people somebody follows (docs/spec.md, "Profile"), from the stored follow list, as it was when the page was
/// opened: whoever the reader follows no longer stays where they are.
@MainActor @Observable
final class FollowedPeople {
  /// Nil until the list was read. Those followed last come first.
  private(set) var people: [PublicKey]?
  @ObservationIgnored private let author: PublicKey
  @ObservationIgnored private let writer: AccountWriter

  init(of author: PublicKey, writer: AccountWriter) { (self.author, self.writer) = (author, writer) }

  func read() async {
    guard people == nil else { return }
    people = await writer.read { [author] store in
      try store.events(matching: Filter(authors: [author], kinds: [RelayLists.contactListKind])).first
        .map { RelayLists.follows(contactList: $0).reversed() }
    }
  }
}

struct FollowedPeopleView: View {
  let model: FollowedPeople
  let people: MessagePeople
  @Environment(\.timelineOpenAuthor) private var openAuthor

  var body: some View {
    List {
      ForEach(model.people ?? [], id: \.self) { person in
        HStack(spacing: 8) {
          Button {
            openAuthor.handler(person)
          } label: {
            ListedPersonRow(person: person, people: people, identifier: "followed.person")
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          FollowButton(person: person)
        }
      }
    }
    .listStyle(.plain)
    .takesBarAway()
    .overlay { if model.people == nil { LatePlanet() } }
    .task { await model.read() }
    .navigationTitle("Following")
    .navigationBarTitleDisplayMode(.inline)
  }
}
