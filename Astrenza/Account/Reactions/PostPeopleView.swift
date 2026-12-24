import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// Who reacted to a post, reposted it and zapped it (docs/spec.md, "Post detail"). A tap on somebody opens their profile.
struct PostPeopleView: View {
  let source: PostThreadSource
  let post: EventID
  /// What was tapped: its people come first.
  let first: PostReactionsPart
  let open: (PublicKey) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let parts = source.reactions.parts(on: post)
    let isCut = source.reactions.isCut
    NavigationStack {
      List {
        ForEach(parts.filter { $0 == first } + parts.filter { $0 != first }) { part in
          let people = source.reactions.people(of: part, on: post)
          Section {
            ForEach(people, id: \.self) { person in
              PostPersonRow(
                person: person, profile: source.profile(of: person), picturesReady: source.reactions.peopleReady,
                satoshis: satoshis(of: person, in: part)
              ) {
                open(person)
              }
              .onAppear { source.appeared(person: person) }
              .onDisappear { source.disappeared(person: person) }
            }
          } header: {
            PostPeopleHeader(
              part: part, count: people.count, isCut: isCut, picturesReady: source.reactions.picturesReady)
          }
        }
      }
      .listStyle(.plain)
      .navigationTitle("Reactions")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }.accessibilityIdentifier("people.close")
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func satoshis(of person: PublicKey, in part: PostReactionsPart) -> Int64? {
    part == .zaps ? source.reactions.zaps.first { $0.person == person }?.satoshis : nil
  }
}

private struct PostPeopleHeader: View {
  let part: PostReactionsPart
  let count: Int
  let isCut: Bool
  let picturesReady: Int

  var body: some View {
    HStack(spacing: 6) {
      switch part {
      case .reaction(let emoji): ReactionGlyph(emoji: emoji, picturesReady: picturesReady)
      case .reposts:
        Image(systemName: "arrow.2.squarepath").foregroundStyle(.green)
        Text("Reposts")
      case .zaps:
        Image(systemName: "bolt.fill").foregroundStyle(.orange)
        Text("Zaps")
      }
      Text(verbatim: count.formatted() + (isCut && part != .zaps ? "+" : "")).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
    .accessibilityAddTraits(.isHeader)
  }

  private var spoken: Text {
    switch part {
    case .reaction(let emoji): Text("\(count) people reacted with \(emoji.spoken)")
    case .reposts: Text("Reposted by \(count) people")
    case .zaps: Text("Zapped by \(count) people")
    }
  }
}

/// Somebody, as a search lists them.
private struct PostPersonRow: View {
  let person: PublicKey
  /// Nil while nobody has it.
  let profile: HomeProfile?
  let picturesReady: Int
  let satoshis: Int64?
  let open: () -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        HomeAvatarCircle(author: person, profile: profile, picturesReady: picturesReady, size: size)
        VStack(alignment: .leading, spacing: 2) {
          name.font(.headline)
          Text(verbatim: profile?.nip05.map { NotSentSection.line("\($0)") } ?? HomeKeyLabel.short(person))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if let satoshis { Text(verbatim: ZapText.sats(satoshis)).font(.subheadline).foregroundStyle(.orange) }
      }
      .lineLimit(1)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("people.person")
  }

  private var name: Text {
    guard let shown = profile?.name else { return Text(verbatim: HomeKeyLabel.short(person)) }
    return HomeRichText.text(
      HomeEmojiText.runs(shown, emoji: profile?.emoji ?? [:]), style: .headline, size: dynamicTypeSize
    ) { ResolverDisplay.shared.image($0, .emoji) }
  }
}
