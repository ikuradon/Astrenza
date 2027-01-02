import AstrenzaDesign
import Compose
import HomeTimeline
import NostrCrypto
import NostrKit
import Observation
import Store
import StoreCore
import SwiftUI
import TimelineSources

/// What the line over the composer's tools knows of the people a post can tell (`ComposerModel.reach`).
@MainActor @Observable
final class ComposerPeople {
  /// The post the first one answers or quotes; nil until it was read, and when it is not on this device any more.
  fileprivate(set) var subject: Event?
  /// Of whom something was read; an empty one when there is none. What shows is `ComposerModel.profile(of:)`.
  fileprivate var profiles: [PublicKey: HomeProfile] = [:]
  /// The pictures of people in the text, as they are posted (`AccountWriter.faces(in:)`).
  fileprivate var faces: [CustomEmoji] = []

  private struct Read {
    let text: String
    let mentions: [Mention]
    /// The account's own emoji and `faces`; nil for a text without a colon, which has no emoji.
    let emoji: (lists: EmojiLists, faces: [CustomEmoji])?
    let tags: [Tag]
  }
  @ObservationIgnored private var read: [PostDraft.ID: Read] = [:]

  /// Each post is read once for each change of its text, however often a view asks. `lists`: the account's emoji, `own`
  /// those of them a typed name stands for.
  fileprivate func tags(of draft: PostDraft, lists: EmojiLists, own: () -> [CustomEmoji]) -> [Tag] {
    let emoji = draft.text.contains(":") ? (lists: lists, faces: faces) : nil
    if let known = read[draft.id], known.text == draft.text, known.mentions == draft.mentions,
      known.emoji?.lists == emoji?.lists, known.emoji?.faces == emoji?.faces
    {
      return known.tags
    }
    let tags = emoji == nil ? draft.writtenTags : draft.writtenTags(people: faces, own: own())
    read[draft.id] = Read(text: draft.text, mentions: draft.mentions, emoji: emoji, tags: tags)
    return tags
  }
}

/// Whom the post being written tells (docs/spec.md, "The composer").
extension ComposerModel {
  /// As it would go out now. Nil: the post it answers or quotes was not read yet, or is gone.
  var reach: PostReach? {
    var context = PostContext.alone
    if let subjectID {
      guard let subject = people.subject, subject.id == subjectID else { return nil }
      context = above == nil ? .quotes(subject.pubkey) : PostContext(answering: subject)
    }
    // Each answers the one before it, and tells whom that one told. An empty one is left out of the thread.
    for draft in thread.posts[..<index] where hasContent(draft) {
      context = .answers(writer.account, telling: reach(of: draft, in: context).told)
    }
    return reach(of: draft, in: context)
  }

  private func reach(of draft: PostDraft, in context: PostContext) -> PostReach {
    let tags = people.tags(of: draft, lists: writer.emoji.lists) { ownEmoji }
    return PostReach(tags, in: context, by: writer.account, notTold: draft.notTold)
  }

  /// Of what the text names between colons, the account's own emoji and people's pictures are read from the store.
  fileprivate struct EmojiToRead: Equatable {
    let account: PublicKey
    let people: [PublicKey]
  }
  fileprivate var emojiToRead: EmojiToRead? {
    guard text.contains(":") else { return nil }
    return EmojiToRead(account: writer.account, people: CustomEmoji.people(in: draft.written()))
  }

  /// Asks no relay.
  func readEmoji() async {
    guard text.contains(":") else { return }
    await writer.emoji.readLists()
    let faces = await writer.faces(in: draft.written())
    if !Task.isCancelled { people.faces = faces }
  }

  /// Whose post a reply answers, when the post does not tell them: one's own, or that of somebody who was left out. Else
  /// they are the first the line names.
  var answeredUntold: PublicKey? {
    guard showsAnswered, thread.after == nil, let author = people.subject?.pubkey, let reach,
      !reach.told.contains(author)
    else { return nil }
    return author
  }

  /// Without it the person gets no `p` tag. The text stays as it is.
  func tell(_ person: PublicKey, _ isTold: Bool) {
    guard !isPosting else { return }
    if isTold { draft.notTold.remove(person) } else { draft.notTold.insert(person) }
  }

  /// With the name the user gave them: it is for their eyes, and goes nowhere with the post. Nil until it was looked for.
  func profile(of person: PublicKey) -> HomeProfile? {
    home.petnames.names.profile(people.profiles[person], of: person)
  }

  /// Nil until it was looked for; then somebody without a name has the start of their key.
  func name(of person: PublicKey) -> String? {
    let profile = profile(of: person)
    let name = profile?.name ?? draft.mentions.first { $0.key == person }?.name
    return name.map(NotSentSection.line) ?? profile.map { _ in HomeKeyLabel.short(person) }
  }

  /// The post the first one answers or quotes, with the people it told.
  func readSubject() async {
    guard let id = subjectID else { return }
    // See `readSurroundings`.
    let event = try? await (thread.after == nil ? home : writer).stored(id)
    if !Task.isCancelled { people.subject = event }
  }

  func readProfiles(of people: [PublicKey]) async {
    let wanted = people.filter { self.people.profiles[$0] == nil }
    guard !wanted.isEmpty else { return }
    let read: @Sendable (any EventStore & Sendable) throws -> [PublicKey: HomeProfile]? = { store in
      var found: [PublicKey: HomeProfile] = [:]
      for person in wanted { found[person] = try Self.profile(of: person, in: store) }
      return found
    }
    var found = await writer.read(read) ?? [:]
    // An account that was chosen for this post may never have met them.
    if writer !== home { found.merge(await home.read(read) ?? [:]) { own, _ in own } }
    for person in wanted {
      self.people.profiles[person] = found[person] ?? HomeProfile(name: nil, picture: nil)
    }
  }
}

/// Over the tools, when there is something to say (docs/spec.md, "The composer"): the people the post tells, whom a tap
/// opens, and its emoji and hashtags. In a reply it always says whom that answers. On a phone held sideways it stands
/// between the tools, where there is room beside them and none over them.
struct ComposerPeopleLine: View {
  let model: ComposerModel
  @State private var isChoosing = false

  /// The composer keeps room for it, whether it is there or not (`ComposerSheet`): what is written does not move when it
  /// comes, in the middle of a word.
  static let height: CGFloat = 32

  var body: some View {
    let (reach, answered) = (model.reach, model.answeredUntold)
    let named = (reach?.people ?? []) + (answered.map { [$0] } ?? [])
    // The stack stays when there is nothing in it, to hear what is to be read.
    VStack(spacing: 0) {
      if let reach, !reach.isEmpty || answered != nil {
        PeopleBesideFound {
          people(reach, answers: answered.map(replying))
          if !reach.emoji.isEmpty || !reach.hashtags.isEmpty {
            ComposerFound(emoji: reach.emoji, hashtags: reach.hashtags)
          }
        }
        .frame(height: Self.height)
      } else if reach == nil, model.subject != .missing {
        // Until the post is read, which takes a moment.
        Color.clear.frame(height: Self.height)
      }
    }
    // As the system's own bars: a larger one would take the room to write.
    .grows(to: .tool)
    .disabled(!model.isOpen || model.isPosting)
    .task(id: model.subjectID) { await model.readSubject() }
    .task(id: named) { await model.readProfiles(of: named) }
    .task(id: model.emojiToRead) { await model.readEmoji() }
    .sheet(isPresented: $isChoosing) { ComposerPeopleView(model: model) }
    .makesWay { isChoosing = false }
  }

  @ViewBuilder private func people(_ reach: PostReach, answers: String?) -> some View {
    if !reach.people.isEmpty {
      let lines = lines(reach.told)
      let all = [answers, lines[0]].compactMap(\.self).formatted(.list(type: .and, width: .narrow))
      Button {
        isChoosing = true
      } label: {
        HStack(spacing: 6) {
          // Before the others, who would be taken for the one it answers. It has its room first.
          if let answers { Text(verbatim: answers).lineLimit(1).truncationMode(.middle).layoutPriority(1) }
          ComposerPeopleFaces(model: model, people: Array(reach.told.prefix(3)))
          // How many there are is said however little room there is, unless the line says whom the post answers: beside
          // that their pictures have to do.
          ViewThatFits(in: .horizontal) {
            ForEach(lines.indices, id: \.self) {
              Text(verbatim: lines[$0]).lineLimit(1).truncationMode(.middle)
            }
            if answers != nil { Color.clear.frame(width: 0, height: 1) }
          }
          Image(systemName: "chevron.forward")
            .font(.role(.smallest).weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
        .font(.role(.rowText))
        .foregroundStyle(.textSecondary)
        .frame(height: Self.height)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(all)
      .accessibilityHint("Opens the people, to choose who is told")
      .accessibilityShowsLargeContentViewer { Text(verbatim: all) }
      .accessibilityIdentifier("composer.people")
    } else if let answers {
      // Nobody to tell: a post of one's own.
      Text(verbatim: answers)
        .font(.role(.rowText))
        .foregroundStyle(.textSecondary)
        .lineLimit(1)
        .accessibilityIdentifier("composer.answers")
    } else {
      EmptyView()
    }
  }

  /// The first that has room is shown. Blank until the names are known: it would say one thing first and then another.
  private func lines(_ told: [PublicKey]) -> [String] {
    guard let first = told.first else {
      return [String(localized: "Tells nobody", comment: "In the composer: nobody is told of the post")]
    }
    guard let one = model.name(of: first) else { return [" "] }
    guard told.count > 1 else {
      return [String(localized: "Tells \(one)", comment: "In the composer: the person the post tells")]
    }
    guard let two = model.name(of: told[1]) else { return [" "] }
    let full =
      told.count == 2
      ? String(localized: "Tells \(one) and \(two)", comment: "In the composer: whom the post tells")
      : String(
        localized: "Tells \(one), \(two) and \(told.count - 2) more",
        comment: "In the composer: whom the post tells, two names and how many more people")
    return [
      full,
      String(
        localized: "Tells \(one) and \(told.count - 1) more",
        comment: "In the composer: whom the post tells, one name and how many more people"),
      String(
        localized: "Tells \(told.count) people",
        comment: "In the composer: how many people the post tells, two at least"),
    ]
  }

  private func replying(to person: PublicKey) -> String {
    model.name(of: person).map { String(localized: "Replying to \($0)") } ?? " "
  }
}

/// The first of them, one over the edge of the other.
private struct ComposerPeopleFaces: View {
  let model: ComposerModel
  let people: [PublicKey]

  var body: some View {
    HStack(spacing: -7) {
      ForEach(people, id: \.self) { person in
        SheetAvatar(author: person, profile: model.profile(of: person), size: 22)
          .padding(1.5)
          .background(Color(.systemBackground), in: .avatar(ring: 1.5))
          .zIndex(-Double(people.firstIndex(of: person) ?? 0))
      }
    }
    .accessibilityHidden(true)
  }
}

/// The people have what the emoji and the hashtags leave of the line, and those have at least two fifths of it when
/// they need that.
private struct PeopleBesideFound: Layout {
  private static let spacing: CGFloat = 10

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = sizes.map(\.width).reduce(0, +) + Self.spacing * CGFloat(max(0, sizes.count - 1))
    return CGSize(width: proposal.width ?? width, height: sizes.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    // With a point to spare: the sum of its parts is rounded, and the last of them would be a hair too wide for what the
    // others leave.
    let wanted = subviews.map { $0.sizeThatFits(.unspecified).width + 1 }
    var left = bounds.width
    if subviews.count == 2 {
      left -= Self.spacing + min(wanted[1], max(bounds.width * 0.4, bounds.width - Self.spacing - wanted[0]))
    }
    var start = bounds.minX
    for (subview, wanted) in zip(subviews, wanted) {
      let room = ProposedViewSize(width: min(wanted, left), height: nil)
      subview.place(at: CGPoint(x: start, y: bounds.midY), anchor: .leading, proposal: room)
      // A shorter line may have been taken than there was room for.
      start += subview.sizeThatFits(room).width + Self.spacing
      left = bounds.maxX - start
    }
  }
}

/// Everybody the post can tell, each with a tick.
private struct ComposerPeopleView: View {
  let model: ComposerModel
  @ScaledMetric(relativeTo: .body) private var size = 40.0
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let reach = model.reach
    NavigationStack {
      List {
        Section {
          ForEach(reach?.people ?? [], id: \.self) { person in
            row(person, isTold: reach?.told.contains(person) == true)
          }
        } note: {
          Text("A name without a tick still stands in the post, for everybody to read.")
        }
      }
      .navigationTitle(Text("Who is told", comment: "Title of the people a post can tell, each with a tick"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("composer.people.done")
        }
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func row(_ person: PublicKey, isTold: Bool) -> some View {
    let profile = model.profile(of: person)
    return Button {
      model.tell(person, !isTold)
    } label: {
      HStack(spacing: 12) {
        SheetAvatar(author: person, profile: profile, size: size)
        HomePersonLines(person: person, profile: profile, picturesReady: 0, verdict: nil)
        Spacer(minLength: 0)
        Image(systemName: isTold ? "checkmark.circle.fill" : "circle")
          .imageScale(.large)
          .foregroundStyle(isTold ? AnyShapeStyle(.tint) : AnyShapeStyle(.textSecondary))
          .accessibilityHidden(true)
      }
      .lineLimit(1)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isTold ? .isSelected : [])
    .accessibilityIdentifier("composer.people.person")
  }
}
