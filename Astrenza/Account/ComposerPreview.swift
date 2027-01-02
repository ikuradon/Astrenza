import AstrenzaDesign
import Compose
import HTTPFetch
import HomeTimeline
import NostrCrypto
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

/// What is written, as a list will show it (docs/spec.md, "The composer"): made from what is on this device. Nothing is
/// uploaded, published or looked up for it; only pictures load.
@MainActor
final class ComposerPreview: Identifiable {
  /// The posts as they would go out now, but for the addresses of their pictures. Nobody signed them: they are never
  /// stored, never sent and never leave the preview.
  let posts: [Event]
  let pictures: DraftPictureSet
  let source: DraftRowsSource
  private let feed: PreviewPictures

  fileprivate init(_ posts: [Event], pictures: DraftPictureSet, source: DraftRowsSource, feed: PreviewPictures) {
    (self.posts, self.pictures, self.source, self.feed) = (posts, pictures, source, feed)
    source.resolverFeed = feed
  }

  /// The page behind a link is read once the post is out.
  var hasLinkCard: Bool { source.drafts.contains { source.post($0)?.link != nil } }

  /// The sheet is gone: nothing more loads for it.
  func end() { feed.end() }
}

extension ComposerModel {
  /// Nil when there is nothing to show, or when a post would be refused: that one is shown, with the reason. `route` and
  /// `images`: where its pictures come from.
  func preview(
    by route: PictureRoute? = nil, from images: ImageCache? = ResolverDisplay.shared.images
  ) async -> ComposerPreview? {
    guard canPost else { return nil }
    ComposerTextEdit.endConversion()
    await pictures.loadThumbnails()
    var thread = thread
    if let after = thread.after, await writer.isGone(after) { thread.lastIsGone() }
    var (posts, drafted) = ([Event](), DraftPictureSet())
    // The one answered or quoted, should neither store have it: it may come from a search (`AccountWriter.lent`).
    var named: Event?
    for (number, draft) in thread.posts.enumerated() where hasContent(draft) {
      do throws(WriteProblem) {
        // Those after the first answer a post that is not there yet; the line between them says so.
        let kind = try await posts.isEmpty ? writer.kind(at: place, after: thread.after) : .alone
        named = named ?? kind.event
        var post = await writer.finished(draft)
        post.pictures = pictures.expected(of: draft.id)
        for (address, picture) in zip(post.pictures.map(\.url), pictures.items(of: draft.id)) {
          drafted.addresses.insert(address)
          drafted.images[address] = pictures.thumbnails[picture.sha256]
        }
        posts.append(try unsigned(post, as: kind, at: Int64(Date.now.timeIntervalSince1970) + Int64(number)))
      } catch {
        show(number)
        refuse(error)
        return nil
      }
    }
    let source = DraftRowsSource { ResolverDisplay.shared.image($0, $1) != nil }
    source.setPetnames(home.petnames.names)
    source.take(posts, context: await context(for: posts) + [named].compactMap(\.self), known: knownProfiles)
    drafted.typed = source.pictures.subtracting(drafted.addresses)
    return ComposerPreview(
      posts, pictures: drafted, source: source,
      feed: PreviewPictures(for: source, drafted, by: route, from: images))
  }

  /// `second`: another one for each post, or two with the same words would be one event.
  private func unsigned(
    _ post: FinishedPost, as kind: PostKind, at second: Int64
  ) throws(WriteProblem) -> Event {
    let draft: EventDraft
    do {
      draft = try kind.draft(of: post, by: writer.account, createdAt: second)
    } catch {
      throw .refused(error)
    }
    // No signature at all, since it goes nowhere (`ComposerPreview.posts`).
    guard let nothing = Signature(bytes: [UInt8](repeating: 0, count: 64)) else { throw .notSigned }
    return Event(
      id: draft.id(by: writer.account), pubkey: writer.account, createdAt: draft.createdAt, kind: draft.kind,
      tags: draft.tags, content: draft.content, sig: nothing)
  }

  /// An account that was chosen for this post may never have met the people and posts in it.
  private func context(for posts: [Event]) async -> [Event] {
    let own = await writer.read { try DraftRowsSource.context(for: posts, in: $0) } ?? []
    guard writer !== home else { return own }
    return own + (await home.read { try DraftRowsSource.context(for: posts, in: $0) } ?? [])
  }

  private var knownProfiles: [PublicKey: HomeProfile] {
    var known: [PublicKey: HomeProfile] = [:]
    if case .post(let post) = subject { known[post.author] = post.profile }
    known[writer.account] = author.profile
    return known
  }
}

extension DraftRowsSource {
  /// The addresses of the pictures in the posts themselves, not in one they quote.
  fileprivate var pictures: Set<String> {
    var pictures: Set<String> = []
    for draft in drafts {
      guard case .media(let media) = post(draft)?.body else { continue }
      for item in media where !item.isVideo { pictures.insert(item.url) }
    }
    return pictures
  }
}

extension PostKind {
  /// The post it answers or quotes.
  fileprivate var event: Event? {
    switch self {
    case .alone: nil
    case .reply(let answered, _): answered
    case .quote(let quoted, _): quoted
    }
  }
}

/// Loads the pictures of people, emoji and a quoted post, each once. Whatever else a list asks for (a linked page, a post
/// that is missing, a profile, an address's check) is not asked. Of the draft's own pictures the attached ones are here
/// already, and one whose address was typed loads at a tap.
@MainActor
private final class PreviewPictures: HomeResolverFeed {
  private weak var source: DraftRowsSource?
  private let drafted: DraftPictureSet
  private let route: PictureRoute?
  private let images: ImageCache?
  private var asked: Set<ResolveJob> = []
  private var loads: [Task<Void, Never>] = []

  init(for source: DraftRowsSource, _ drafted: DraftPictureSet, by route: PictureRoute?, from images: ImageCache?) {
    (self.source, self.drafted, self.route, self.images) = (source, drafted, route, images)
  }

  func send(_ input: ResolveScheduler.Input) {
    switch input {
    case .window(let visible, _):
      for job in visible where asked.insert(job).inserted { load(job, tapped: false) }
    case .tapped(let job): load(job, tapped: true)
    default: break
    }
  }

  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) { send(input) }

  private func load(_ job: ResolveJob, tapped: Bool) {
    guard let images, case .image(let url, let use) = job, !drafted.addresses.contains(url) else { return }
    // As somebody's avatar it loads like every other.
    let isTyped = [.media, .mediaCell].contains(use) && drafted.typed.contains(url)
    let mayDownload = tapped || !isTyped && !ResolverDisplay.shared.picturesWait
    loads.append(
      Task { [weak source, route] in
        let outcome = await images.loadOutcome(url, use, by: route, mayDownload: mayDownload, tapped: tapped)
        if outcome == .ready, !Task.isCancelled { source?.receive(resolved: [.image(url, use)]) }
      })
  }

  func end() {
    for load in loads { load.cancel() }
    loads = []
  }
}

// MARK: - The sheet

/// Opens the preview of what is being written: from the menu, and from the emoji over the tools.
struct OpenComposerPreview: Sendable {
  let handler: @MainActor @Sendable () -> Void

  static let none = OpenComposerPreview {}
}

extension EnvironmentValues {
  @Entry var openComposerPreview = OpenComposerPreview.none
}

/// The composer, over which the preview opens.
struct ComposerPreviewed: ViewModifier {
  let model: ComposerModel
  @State private var preview: ComposerPreview?
  @State private var isBeingMade = false
  @Environment(\.pictureRoute) private var route

  func body(content: Content) -> some View {
    content
      .environment(\.openComposerPreview, OpenComposerPreview { open() })
      .sheet(item: $preview) { ComposerPreviewSheet(preview: $0) }
      .makesWay { preview = nil }
  }

  private func open() {
    guard !isBeingMade else { return }
    isBeingMade = true
    Task {
      let made = await model.preview(by: route)
      isBeingMade = false
      // Post may have been tapped meanwhile.
      if model.canPost { preview = made }
    }
  }
}

private struct ComposerPreviewSheet: View {
  let preview: ComposerPreview
  /// The posts whose whole text shows.
  @State private var unfolded: Set<EventID> = []
  @Environment(\.dismiss) private var dismiss
  @Environment(\.rowLook) private var look

  /// A text around a quote is laid out at this height, hidden, to measure it: no more than any post needs.
  private static let allLines = 1_000

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(preview.source.drafts, id: \.self) { id in
            if let post = preview.source.post(id) { row(post) }
          }
          if preview.hasLinkCard {
            Text("Link cards are filled in once the post is out.")
              .font(.role(.detail))
              .foregroundStyle(.textSecondary)
              .padding(.horizontal, 16)
              .padding(.vertical, 12)
              .accessibilityIdentifier("composer.preview.links")
          }
        }
      }
      .navigationTitle(Text("Preview", comment: "The post being written, as a list will show it"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("composer.preview.done")
        }
      }
    }
    .presentationDetents([.medium, .large])
    // On the ground a list has.
    .presentationBackground(Color(.systemBackground))
    .environment(\.draftPictures, preview.pictures)
    .environment(\.timelineRowActions, actions)
    // Nothing can be done with a post that is not out.
    .environment(\.accountWriter, nil)
    .onDisappear { preview.end() }
  }

  private func row(_ post: HomePost) -> some View {
    let drafts = preview.source.drafts
    return HomePostRowContent(post: post)
      .listedPostPadding(of: post, look)
      .background(alignment: .topLeading) {
        PostThreadLine(above: post.id != drafts.first, below: post.id != drafts.last).padding(.leading, 16)
      }
      .environment(\.postLines, unfolded.contains(post.id) ? Self.allLines : TimelineLayoutPolicy.postLineLimit)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("composer.preview.post")
      .onAppear { preview.source.appeared(post.id) }
      .onDisappear { preview.source.disappeared(post.id) }
  }

  /// "Show", "Load" and "Read more" work. Nothing leads away from what is being written.
  private var actions: TimelineRowActions {
    TimelineRowActions(
      perform: { [source = preview.source] in source.perform($0) }, openAuthor: { _ in },
      openNote: { name, _ in
        if case .id(let id) = name, preview.source.drafts.contains(id) { unfolded.insert(id) }
      }, openWeb: { _ in })
  }
}
