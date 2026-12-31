import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// An opened post shows a card for everything it quotes and links, each in a row of its own.
@MainActor
struct OpenedPostCardsTests {
  private typealias Detail = PostThreadRowsTests.Detail
  private static let alice = TestSigner(label: "cards-alice")
  private static let bob = TestSigner(label: "cards-bob")

  /// The jobs the rows near the screen want, as last sent.
  private final class Feed: HomeResolverFeed {
    private(set) var visible: [ResolveJob] = []
    private(set) var ahead: [ResolveJob] = []

    func send(_ input: ResolveScheduler.Input) {
      if case .window(let visible, let ahead) = input { (self.visible, self.ahead) = (visible, ahead) }
    }
    func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) { send(input) }

    /// The notes and pages among them.
    var cards: [[ResolveJob]] {
      [visible, ahead].map { jobs in
        jobs.filter { job in
          switch job {
          case .note, .preview: true
          default: false
          }
        }
      }
    }
  }

  private func note(_ second: Int64, _ content: String, _ tags: [NostrKit.Tag] = []) -> Event {
    Self.bob.sign(createdAt: second, kind: 1, tags: tags, content: content)
  }

  private func code(_ event: Event) throws -> String { try NostrURI.uri(for: .note(event.id)) }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  /// What the opened post's rows show, in order: a card by what it quotes or links.
  private func parts(_ detail: Detail) -> [String] {
    detail.rows.rowIDs.compactMap { id in
      func words(_ runs: [HomeTextRun]) -> String {
        runs.map { run in
          switch run {
          case .text(let text): text
          case .link(let label, _): label
          case .note: "(note)"
          default: "?"
          }
        }.joined()
      }
      switch detail.rows.row(id)?.threadRow {
      case .opened(_, _, let part):
        return switch part {
        case .head(let runs), .text(let runs): words(runs)
        default: "<\(part)>"
        }
      case .card(_, let card): return "[\(card.link ?? card.quotedPost?.text ?? "?")]"
      default: return nil
      }
    }
  }

  /// Every quote in its place, every link once under the pictures, ten of each, and a line that says there are more. The
  /// same post as an answer to another has one card of each.
  @Test func anOpenedPostHasEveryCardUpToTenAndAReplyOneOfEach() async throws {
    let quoted = (1...12).map { note(Int64($0), "quote \($0)") }
    let start = note(100, "start")
    let links = (1...12).map { "https://page\($0).example.com" }
    let content =
      try "all " + quoted.enumerated().map { "\(try code($1)) after \($0 + 1)" }.joined(separator: " ")
      + " https://media.example.com/a.jpg \(links[0]) " + links.joined(separator: " ")
    let opened = Self.alice.sign(
      createdAt: 200, kind: 1, tags: [["e", start.id.hex, "", "root"], ["q", quoted[1].id.hex]], content: content)

    let shown = parts(try await Detail(opened, quoted + [start]))
    #expect(shown.first == "all")
    for number in 1...9 {
      #expect(shown[number * 2 - 1...number * 2].elementsEqual(["[quote \(number)]", "after \(number)"]))
    }
    #expect(shown[19] == "[quote 10]")
    #expect(shown[20].hasPrefix("after 10 (note) after 11 (note) after 12 page1.example.com"))
    #expect(shown[21...].elementsEqual(["<media>"] + links.prefix(10).map { "[\($0)]" } + ["<more>", "<foot>"]))

    let above = try await Detail(start, quoted + [opened])
    let reply = try #require(above.rows.row(row(opened))?.threadRow?.post)
    #expect(reply.quote == quoted[1].postName && reply.link == links[0])
    #expect(above.rows.rowIDs.count { above.rows.row($0)?.threadRow?.post?.id == opened.id } == 1)
  }

  /// A post without a card, and one its warning covers, is one row.
  @Test func aPostIsOneRowWithoutCardsAndWhileItsWarningCoversIt() async throws {
    #expect(parts(try await Detail(note(100, "words"))) == ["<whole>"])
    let covered = note(100, "words https://page.example.com", [["content-warning", "heights"]])
    let detail = try await Detail(covered)
    #expect(parts(detail) == ["<whole>"])
    detail.rows.perform(.revealPost(covered.id))
    detail.rows.tick(now: 2)
    #expect(parts(detail) == ["words page.example.com", "[https://page.example.com]", "<foot>"])
  }

  /// Only the cards near the screen are asked for. What is stored is drawn from the first batch on, and is not.
  @Test func onlyTheCardsNearTheScreenAreAskedFor() async throws {
    let (stored, near, far) = (note(1, "stored"), note(2, "near"), note(3, "far"))
    let opened = note(
      200,
      "a \(try code(stored)) b \(try code(near)) c \(try code(far)) d https://one.example.com https://two.example.com")
    let detail = try await Detail(opened, [stored])
    #expect(parts(detail).prefix(4) == ["a", "[stored]", "b", "[?]"])
    #expect(detail.batches.count == 1)

    let feed = Feed()
    detail.source.resolverFeed = feed
    let ids = detail.rows.rowIDs
    func looks(_ visible: Range<Int>, _ ahead: Range<Int>) async {
      detail.hold.window = TimelineResolveWindow(visible: Array(ids[visible]), ahead: Array(ids[ahead]))
      detail.rows.tick(now: 2)
      await Task.yield()
    }
    await looks(0..<3, 3..<5)
    #expect(feed.cards == [[], [.note(near.postName)]])
    await looks(3..<8, 8..<10)
    #expect(
      feed.cards == [
        [.note(near.postName), .note(far.postName), .preview("https://one.example.com")],
        [.preview("https://two.example.com")],
      ])
  }

  /// "Show" on one card opens that one.
  @Test func showOpensOneCardAlone() async throws {
    let quoted = (1...2).map { note($0, "quote \($0)", [["content-warning", ""]]) }
    let opened = note(200, "a \(try code(quoted[0])) b \(try code(quoted[1])) c")
    let detail = try await Detail(opened, quoted)
    func covered() -> [Bool] {
      detail.rows.rowIDs.compactMap { detail.rows.row($0)?.threadRow }.compactMap { row in
        guard case .card(_, let card) = row else { return nil }
        return HomeTimelineSource.layout(of: card).quote == .covered
      }
    }
    #expect(covered() == [true, true])
    guard case .card(_, let first) = detail.rows.row(detail.rows.rowIDs[1])?.threadRow else {
      Issue.record("the first card")
      return
    }
    detail.rows.perform(.revealQuote(first.id))
    detail.rows.tick(now: 2)
    #expect(covered() == [false, true])
    #expect(detail.batches.last.map { Array($0.heightChanges.keys) } == [detail.rows.rowIDs[1]])
  }

  /// A quoted post arrives while the top of its card is above the screen: the card grows upwards, and the words under it
  /// stay. With "Show" it unfolds from where it is.
  @Test(arguments: [false, true]) func aCardAtTheTopEdgeGrowsAwayFromWhatIsRead(byTap: Bool) async throws {
    let quoted = note(1, "quoted", byTap ? [["content-warning", ""]] : [])
    let opened = note(200, "a \(try code(quoted)) b")
    let detail = try await Detail(opened, byTap ? [quoted] : [])
    let (card, words) = (detail.rows.rowIDs[1], detail.rows.rowIDs[2])
    detail.moved(offset: -400, screens: -0.5)
    detail.placement.others = [card: -20, words: 30]
    detail.rows.readingAnchor = TimelineAnchor(rowID: card, offset: -20)
    detail.hold.rowsOnScreen = [card, words]
    if byTap {
      guard case .card(_, let post) = detail.rows.row(card)?.threadRow else { return }
      detail.rows.perform(.revealQuote(post.id))
      detail.rows.tick(now: 2)
    } else {
      try await detail.take([quoted])
    }
    #expect(detail.batches.last?.heightChanges.keys.contains(card) == true)
    #expect(detail.rows.pendingRestore == (byTap ? nil : TimelineAnchor(rowID: words, offset: 30)))
  }
}
