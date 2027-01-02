import AstrenzaDesign
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources

/// Who reacted to a post, reposted it and zapped it (docs/spec.md, "Post detail"). A tap on somebody opens their profile,
/// and a long press offers what they wrote around then.
struct PostPeopleView: View {
  let source: PostThreadSource
  let post: EventID
  /// What was tapped: its people come first.
  let start: PostPeopleStart
  let open: @MainActor (PublicKey) -> Void
  /// Whose posts open from here (`AccountWriter.around`); it closes the sheet.
  let writer: AccountWriter?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let parts = source.reactions.parts(on: post)
    let isCut = source.reactions.isCut
    let first = parts.filter { start.part == nil ? $0.isReaction : $0 == start.part }
    NavigationStack {
      List {
        if first.isEmpty { PostPeopleNone(start: start, reactions: source.reactions) }
        ForEach(first + parts.filter { !first.contains($0) }) { part in
          let people = source.reactions.people(of: part, on: post)
          Section {
            ForEach(people, id: \.self) { person in
              PostPersonRow(
                person: person, profile: source.profile(of: person, in: part),
                picturesReady: source.reactions.peopleReady,
                verdict: source.addressVerdict(of: person), satoshis: satoshis(of: person, in: part)
              ) {
                open(person)
              }
              .background { ListedMenuMark(menu: menu(of: person, in: part)) }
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
      .background { ListedPostMenus().accessibilityHidden(true) }
      .navigationTitle("Reactions")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("people.close")
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  /// None of a zap's time: several of somebody are one row.
  private func menu(of person: PublicKey, in part: PostReactionsPart) -> ListedMenu {
    let pressed = PressedPerson(
      key: person, profile: source.profile(of: person, in: part), second: source.reactions.time(of: person, in: part))
    return ListedMenu(groups: { PersonMenu.row(of: pressed, writer: writer, open: open) }, open: { open(person) })
  }

  private func satoshis(of person: PublicKey, in part: PostReactionsPart) -> Int64? {
    part == .zaps ? source.reactions.zaps.first { $0.person == person }?.satoshis : nil
  }
}

extension PostReactionsPart {
  fileprivate var isReaction: Bool { if case .reaction = self { true } else { false } }
}

/// In place of the people asked for, while relays are asked and when nobody was found.
private struct PostPeopleNone: View {
  let start: PostPeopleStart
  let reactions: PostReactionsSource

  var body: some View {
    let asking = start.part == .zaps ? reactions.zapsAsked : reactions.acts
    Section {
      VStack(alignment: .leading, spacing: 4) {
        switch asking {
        case .running: LoadingPlanet(size: .small)
        case .ended: Text(none)
        case .unanswered:
          Text(none)
          Text("Some relays did not answer").font(.role(.detail))
        }
      }
      .foregroundStyle(.textSecondary)
      .frame(minHeight: 44)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("people.none")
    } header: {
      HStack(spacing: 6) {
        switch start.part {
        case .reposts: PostPeopleHeader.reposts
        case .zaps: PostPeopleHeader.zaps
        case .reaction, nil:
          Image(systemName: "heart.fill").foregroundStyle(.likeSign)
          Text("Reactions")
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
    }
  }

  private var none: LocalizedStringKey {
    switch start.part {
    case .reposts: "No reposts found"
    case .zaps: "No zaps found"
    case .reaction, nil: "No reactions found"
    }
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
      case .reposts: Self.reposts
      case .zaps: Self.zaps
      }
      Text(verbatim: count.formatted() + (isCut && part != .zaps ? "+" : "")).foregroundStyle(.textSecondary)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
    .accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder static var reposts: some View {
    Image(systemName: "arrow.2.squarepath").foregroundStyle(.doneSign)
    Text("Reposts")
  }

  @ViewBuilder static var zaps: some View {
    Image(systemName: "bolt.fill").foregroundStyle(.zapSign)
    Text("Zaps")
  }

  private var spoken: Text {
    switch part {
    case .reaction(let emoji): Text("\(count) people reacted with \(emoji.spoken)")
    case .reposts: Text("Reposted by \(count) people")
    case .zaps: Text("Zapped by \(count) people")
    }
  }
}

/// Somebody, as a search lists them. The mark beside the address is one that is known already: a list of hundreds asks
/// no server for them.
private struct PostPersonRow: View {
  let person: PublicKey
  /// Nil while nobody has it.
  let profile: HomeProfile?
  let picturesReady: Int
  let verdict: NIP05Verdict?
  let satoshis: Int64?
  let open: () -> Void
  @ScaledMetric(relativeTo: .body) private var size = 40.0

  var body: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        HomeAvatarCircle(author: person, profile: profile, picturesReady: picturesReady, size: size)
        HomePersonLines(person: person, profile: profile, picturesReady: picturesReady, verdict: verdict)
        Spacer(minLength: 0)
        if let satoshis { Text(verbatim: ZapText.sats(satoshis)).font(.role(.rowText)).foregroundStyle(.zapText) }
      }
      .lineLimit(1)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("people.person")
  }
}
