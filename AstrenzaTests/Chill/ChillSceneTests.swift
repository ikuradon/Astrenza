import CoreGraphics
import Foundation
import HomeTimeline
import Testing

@testable import Astrenza

/// The scenes of chill mode (docs/spec.md, "Chill mode"), without a clock and a screen: a frame is a number.
struct ChillSceneTests {
  private func pixels(_ image: CGImage) -> [UInt32] {
    guard let data = image.dataProvider?.data as Data? else { return [] }
    return data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
  }

  private func paint(_ stage: inout ChillStage, _ look: ChillLook) throws -> [UInt32] {
    let picture = stage.paint(look)
    return pixels(try #require(picture).image)
  }

  /// Something goes on in each of them, its surprise comes and goes, and no colour is there but its own sixteen.
  @Test(arguments: ChillKind.all)
  func aSceneGoesOnThroughItsSurprise(_ kind: ChillKind) throws {
    var stage = ChillStage(kind, seed: 5, often: .always)
    let look = ChillLook(time: "21:08", band: ChillBand(top: kind.band.top, rows: ChillBand.least, writer: 4))
    let colors = Set(kind.colors.map { $0 | 0xFF00_0000 })
    var found: [Int] = []
    var before: [UInt32] = []
    var frame = 0
    while found.count < 2, frame < 900 {
      let painted = stage.paint(look)
      let picture = try #require(painted)
      if let surprise = picture.found {
        #expect(surprise == kind.surprise)
        found.append(frame)
      }
      if frame.isMultiple(of: 20) {
        let now = pixels(picture.image)
        #expect(now.count == ChillCells.count && Set(now).isSubset(of: colors))
        #expect(now != before, "nothing goes on at \(frame)")
        before = now
      }
      frame += 1
    }
    try #require(found.count == 2)
    #expect(found[1] - found[0] > kind.lasts, "it begins anew before it ended")
  }

  /// With "Never" none comes, and in a still picture nothing goes on.
  @Test func aStillPictureStaysAsItIs() throws {
    var stage = ChillStage(.moon, seed: 5, often: .never)
    let found = (0..<200).compactMap { _ in stage.paint(ChillLook())?.found }
    #expect(found.isEmpty)
    let first = try paint(&stage, ChillLook(isStill: true, time: "9:08"))
    let second = try paint(&stage, ChillLook(isStill: true, time: "9:08"))
    let third = try paint(&stage, ChillLook(isStill: true, time: "9:09"))
    #expect(first == second && first != third)
  }

  /// After ten minutes most of the light is gone. Before it came nothing is there.
  @Test(arguments: ChillKind.all)
  func aSceneGrowsDimmerAndComesCellByCell(_ kind: ChillKind) throws {
    var stage = ChillStage(kind, seed: 5, often: .never)
    func light(_ look: ChillLook) throws -> Double {
      try paint(&stage, look).reduce(0) { sum, pixel in
        sum + [16, 8, 0].reduce(0.0) { $0 + Double(pixel >> $1 & 0xFF) }
      }
    }
    let whole = try light(ChillLook(isStill: true))
    let dark = try light(ChillLook(isStill: true, dark: 1))
    #expect(dark < whole * 0.45)
    let half = try paint(&stage, ChillLook(isStill: true, open: 0.5)).count { $0 == 0 }
    #expect(abs(Double(half) / Double(ChillCells.count) - 0.5) < 0.05)
    let none = try light(ChillLook(isStill: true, open: 0))
    #expect(none == 0)
  }

  // MARK: - What lies over it

  @Test func firstItSaysHowToEndAndThenPostsComeOneByOne() {
    var talk = ChillTalk()
    var asked = 0
    func post() -> ChillPost? {
      asked += 1
      return nil
    }
    #expect(talk.words == .howToEnd && talk.left >= ChillCells.columns)
    for _ in 0..<16 { talk.step(post) }
    #expect(talk.left == ChillBand.side)
    for _ in 0..<44 { talk.step(post) }
    #expect(talk.words == .howToEnd && talk.left == ChillBand.side)
    for _ in 0..<17 { talk.step(post) }
    #expect(talk.words == nil && asked == 0)
    // Nobody has one: it looks again, and nothing else happens.
    for _ in 0..<60 { talk.step(post) }
    #expect(talk.words == nil && asked > 0)
  }

  /// A post comes in, stands and leaves, and after a rest the next one comes.
  @MainActor
  @Test func thePostsComeOneAfterTheOther() throws {
    let posts = try ["one", "two"].map { words in
      let post = try #require(HomePost(event: HomeFixtures.event(HomeFixtures.key(1), 100, content: words)))
      return try #require(ChillPost(post))
    }
    var left = posts
    var talk = ChillTalk()
    var seen: [ChillTalk.Words?] = []
    for _ in 0..<500 {
      if seen.last != .some(talk.words) { seen.append(talk.words) }
      talk.step { left.isEmpty ? nil : left.removeFirst() }
    }
    #expect(seen == [.howToEnd, nil, .post(posts[0]), nil, .post(posts[1]), nil])
  }

  /// Whatever the screen and the size of the text, the words are on it. A phone's screen is filled.
  @Test(arguments: [
    (CGSize(width: 402, height: 874), true), (CGSize(width: 375, height: 667), true),
    (CGSize(width: 874, height: 402), false), (CGSize(width: 1024, height: 1366), false),
  ])
  func theBandIsWhereItCanBeSeen(_ screen: CGSize, _ fills: Bool) {
    let place = ChillPlace(on: screen, words: 60)
    #expect(place.isWhole != fills)
    let isFull = place.size.width >= screen.width - 1 && place.size.height >= screen.height - 1
    #expect(isFull == fills)
    #expect(ChillPlace(on: .zero, words: 60).isWhole)
    for kind in ChillKind.all {
      for height in [60.0, 130] {
        let band = ChillPlace(on: screen, words: height).band(kind.band)
        #expect(band.top > place.seen.lowerBound && band.top + band.rows <= place.seen.upperBound)
        #expect(CGFloat(band.rows) * place.cell > height)
      }
    }
  }

  @MainActor
  @Test func theTimeIsWrittenAsThePhoneWritesIt() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    func time(_ hours: Int, _ locale: String) -> String {
      ChillRun.time(Date(timeIntervalSince1970: Double(hours * 3600 + 300)), in: calendar, Locale(identifier: locale))
    }
    let (long, short) = (
      [time(0, "ja_JP"), time(9, "de_DE")], [time(0, "en_US"), time(12, "en_US"), time(21, "en_US")]
    )
    #expect(long == ["00:05", "09:05"])
    #expect(short == ["12:05", "12:05", "9:05"])
  }
}
