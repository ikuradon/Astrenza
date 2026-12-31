import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows
import TimelineSources

@testable import Astrenza

/// Chill mode while it runs (docs/spec.md, "Chill mode"): the screen that stays on, its end, and which posts come.
@MainActor
struct ChillRunTests {
  @MainActor
  private final class Phone {
    var battery: Float = 1
    var savesPower = false
    var watches = false
    var staysOn = false

    var awake: ScreenAwake {
      ScreenAwake(
        ScreenAwake.Phone(
          battery: { self.battery }, savesPower: { self.savesPower }, watchesBattery: { self.watches = $0 },
          staysOn: { self.staysOn = $0 }))
    }
  }

  private let phone = Phone()

  // MARK: - The screen

  @Test func theScreenStaysOnUnlessTheBatteryIsLow() {
    let awake = phone.awake
    awake.begin()
    #expect(phone.staysOn && phone.watches)
    func staysOn(_ battery: Float, savesPower: Bool = false) -> Bool {
      (phone.battery, phone.savesPower) = (battery, savesPower)
      awake.look()
      return phone.staysOn
    }
    #expect(!staysOn(0.19) && staysOn(0.2) && !staysOn(0.9, savesPower: true))
    // Nobody knows how much is left.
    #expect(staysOn(-1))
    awake.end()
    awake.look()
    #expect(!phone.staysOn && !phone.watches)
  }

  /// Also by whoever forgot to say so.
  @Test func theScreenIsGivenBackWithWhatAskedForIt() {
    var awake: ScreenAwake? = phone.awake
    awake?.begin()
    #expect(phone.staysOn)
    awake = nil
    #expect(!phone.staysOn && !phone.watches)
  }

  private func run(_ kind: ChillKind = .moon) -> ChillRun {
    ChillRun(kind, posts: ChillPosts { [] }, farSide: FarSide(store: MemoryPreferences()), awake: phone.awake)
  }

  private func wait(_ isTrue: () -> Bool) async throws {
    for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(20)) }
    #expect(isTrue())
  }

  /// A tap: it goes in half a second, and the screen may go dark again. In a still picture it goes at once.
  @Test(arguments: [false, true]) func aTapEndsIt(isStill: Bool) async throws {
    let run = run()
    let task = Task { await run.run(isStill: isStill) }
    try await wait { run.picture != nil && phone.staysOn }
    run.end()
    if isStill { #expect(run.isOver) }
    try await wait { run.isOver }
    task.cancel()
    await task.value
    #expect(!phone.staysOn)
  }

  /// A call or the app switcher stops it without ending it; a tap ends it then too.
  @Test func awayFromTheFrontNothingGoesOn() async throws {
    let run = run()
    let task = Task { await run.run(isStill: false) }
    try await wait { run.picture != nil }
    task.cancel()
    await task.value
    #expect(!phone.staysOn && !run.isOver)
    let picture = run.picture
    try await Task.sleep(for: .milliseconds(300))
    #expect(run.picture === picture)
    run.end()
    #expect(run.isOver)
  }

  /// Low Power Mode goes on or off meanwhile: the next way of showing it begins before the last one has ended.
  @Test func theScreenStaysOnFromOneWayToTheNext() async throws {
    let run = run()
    let first = Task { await run.run(isStill: true) }
    try await wait { run.picture != nil }
    first.cancel()
    let second = Task { await run.run(isStill: false) }
    await first.value
    try await Task.sleep(for: .milliseconds(250))
    #expect(phone.staysOn)
    second.cancel()
    await second.value
    #expect(!phone.staysOn)
  }

  /// A still picture is drawn anew when the minute is over, once it goes dimmer, and to take the first line away.
  @Test func aStillPictureWaitsForTheNextMinute() {
    let date = Date(timeIntervalSince1970: 60 * 1_000 + 20)
    func rest(_ seconds: Double, isFirst: Bool = false) -> Int {
      Int(ChillRun.rest(at: date, after: seconds, isFirst: isFirst))
    }
    #expect(rest(0, isFirst: true) == 5 && rest(30) == 40 && rest(570) == 30 && rest(700) == 40)
    #expect(ChillRun.dark(after: 599, isStill: true) == 0 && ChillRun.dark(after: 600.1, isStill: true) == 1)
    #expect(ChillRun.dark(after: 605, isStill: false) == 0.5 && ChillRun.dark(after: 5_000, isStill: false) == 1)
  }

  // MARK: - The posts

  private func post(_ content: String, _ time: Int64 = 100, tags: [NostrKit.Tag] = []) throws -> HomePost {
    var post = try #require(
      HomePost(event: HomeFixtures.event(HomeFixtures.key(1), time, tags: tags, content: content)))
    post.profile = HomeProfile(name: "Alice :star:", picture: nil, emoji: ["star": "https://example.com/star.png"])
    return post
  }

  /// The name and the words on one line; nothing that is folded, covered, an answer, or has no words of its own.
  @Test func onlyPostsWithWordsOfTheirOwnDriftBy() throws {
    let words = try #require(ChillPost(post("Good\n\nevening https://example.com/a.jpg")))
    #expect(words.text == "Good evening" && words.name == "Alice")
    var nobody = try post("hello")
    nobody.profile = nil
    #expect(ChillPost(nobody)?.name == HomeKeyLabel.short(nobody.author))
    #expect(try ChillPost(post(String(repeating: "long ", count: 200)))?.text.count == 240)

    let other = HomeFixtures.event(HomeFixtures.key(2), 50)
    #expect(try ChillPost(post("https://example.com/a.jpg")) == nil)
    #expect(try ChillPost(post("https://example.com/page")) == nil)
    #expect(try ChillPost(post("the end", tags: [["content-warning", "spoiler"]])) == nil)
    #expect(try ChillPost(post("yes", tags: [["e", other.id.hex, "", "root"], ["p", other.pubkey.hex]])) == nil)
    #expect(ChillPost(HomeNoteCardTests.post(.repost, .notFound, body: try post("hello"))) == nil)
    var folded = try post("hello")
    folded.mute = .folded(.manyHashtags)
    #expect(ChillPost(folded) == nil)
  }

  /// Each of them once before one comes again.
  @Test func thePostsComeByTurns() throws {
    let rows = try (1...3).map { number in
      let post = try post("post \(number)", Int64(number))
      return TimelineRowModel(id: TimelineRowID(post.id.hex), content: .post(post))
    }
    let posts = ChillPosts { rows }
    for _ in 0..<2 { #expect(Set((1...3).compactMap { _ in posts.next()?.text }).count == 3) }
    #expect(ChillPosts { [] }.next() == nil)
  }
}
