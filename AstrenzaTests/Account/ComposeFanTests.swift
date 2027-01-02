import CoreGraphics
import NostrKit
import Store
import Testing

@testable import Astrenza

/// What a drag from the button for a new post opens (docs/spec.md, "The compose button").
@MainActor @Suite(.hangCap)
struct ComposeFanTests {
  /// The screen without its round corners, and the room between the bars in it: a large phone, the smallest, and one held
  /// sideways.
  nonisolated static let screens = [
    (CGRect(x: 0, y: 62, width: 440, height: 860), CGRect(x: 0, y: 116, width: 440, height: 750)),
    (CGRect(x: 0, y: 50, width: 375, height: 728), CGRect(x: 0, y: 104, width: 375, height: 610)),
    (CGRect(x: 62, y: 0, width: 750, height: 381), CGRect(x: 62, y: 54, width: 750, height: 260)),
  ]

  /// Wherever the button was put: each on the screen with room for the finger, none over another or over the button.
  @Test(arguments: screens, 1...5)
  func theButtonsStandApartOnTheScreen(screen: (whole: CGRect, list: CGRect), count: Int) {
    for edge in [ComposeSpot.Edge.left, .right] {
      for height in stride(from: 0.0, through: 1, by: 0.05) {
        let button = ComposeSpot(edge: edge, height: height).frame(in: screen.list.size)
          .offsetBy(dx: screen.list.minX, dy: screen.list.minY)
        let middle = CGPoint(x: button.midX, y: button.midY)
        let arc = ComposeArc(of: count, around: middle, in: screen.whole)
        let frames = arc.places.map { CGRect(x: $0.x - 22, y: $0.y - 22, width: 44, height: 44) }
        #expect(frames.count == count && frames.allSatisfy { screen.whole.contains($0) }, "\(edge) \(height) \(frames)")
        for (number, place) in arc.places.enumerated() {
          #expect(arc.places[..<number].allSatisfy { apart($0, place) >= 44 }, "\(edge) \(height) \(arc.places)")
          #expect(apart(middle, place) >= 28 + 22)
          // The free side.
          #expect(edge == .left ? place.x >= middle.x - 1 : place.x <= middle.x + 1)
          // Its word is on the screen and covers none of the others, nor itself.
          let word = arc.word(at: number, size: CGSize(width: 100, height: 30))
          let covered = CGRect(x: word.x - 50, y: word.y - 15, width: 100, height: 30)
          #expect(screen.whole.contains(covered), "\(edge) \(height) \(number) \(covered)")
          #expect(frames.allSatisfy { !$0.insetBy(dx: 4, dy: 4).intersects(covered) }, "\(edge) \(height) \(number)")
        }
      }
    }
  }

  /// The hand comes from below, so they are above it as long as there is room.
  @Test func theyAreAboveTheHandAsLongAsThereIsRoom() {
    let screen = Self.screens[0].0
    for y in stride(from: 300.0, through: 820, by: 40) {
      let arc = ComposeArc(of: 4, around: CGPoint(x: 400, y: y), in: screen)
      #expect(arc.places.allSatisfy { $0.y <= y + 1 }, "\(y)")
    }
    #expect(ComposeArc(of: 4, around: CGPoint(x: 400, y: 140), in: screen).places.contains { $0.y > 180 })
  }

  /// The finger means what it is on, or close to. Lifted anywhere else it opens nothing.
  @Test func aFingerOpensWhatItIsLiftedOn() throws {
    let fan = ComposeFan()
    fan.page = Self.screens[0].0
    let middle = CGPoint(x: 400, y: 800)
    let ways = ComposeWay.allCases
    fan.open(ways, around: middle)
    let places = try #require(fan.opened?.arc.places)
    for (way, place) in zip(ways, places) {
      fan.open(ways, around: middle)
      #expect(fan.letGo() == nil && fan.opened == nil, "nothing was chosen yet")
      fan.open(ways, around: middle)
      fan.moved(to: CGPoint(x: place.x + 15, y: place.y - 15))
      #expect(fan.letGo() == way && fan.opened == nil)
      // Back to the button, or far beyond.
      for finger in [middle, CGPoint(x: 100, y: 300)] {
        fan.open(ways, around: middle)
        fan.moved(to: place)
        fan.moved(to: finger)
        #expect(fan.letGo() == nil)
      }
    }
    // A tick for each that was reached, and none while the finger stays on it.
    let ticks = fan.ticks
    fan.open(ways, around: middle)
    for place in [places[0], places[0], places[1]] { fan.moved(to: place) }
    #expect(fan.ticks == ticks + 2)
  }

  /// Only what leads somewhere is offered, and it leads there.
  @Test func theWaysLeadToPicturesAndToWhatWasWritten() async throws {
    let composer = ComposerModelTests()
    let writer = try await composer.writer()
    let pictures: [ComposeWay] = ComposerPictureSource.hasCamera ? [.photos, .camera] : [.photos]
    await writer.readLastDraft()
    #expect(writer.composeWays == pictures)
    writer.compose(by: .photos)
    #expect(writer.composing == ComposerRequest(place: .newPost, source: .photos))
    writer.composing = nil

    let place = DraftPlace.reply(to: ComposerModelTests.post.id)
    writer.saveDraft("half an answer", at: place)
    await writer.readLastDraft()
    #expect(writer.composeWays == pictures + [.drafts, .lastDraft])
    writer.compose(by: .drafts)
    #expect(writer.fan.isShowingDrafts && writer.composing == nil)
    writer.closeSheets()
    #expect(!writer.fan.isShowingDrafts)
    writer.compose(by: .lastDraft)
    #expect(writer.composing?.place == place && writer.composing?.source == nil)

    writer.removeDraft(at: place)
    await writer.readLastDraft()
    #expect(writer.composeWays == pictures)
    // An account that only reads has none: a tap says what is missing.
    writer.signing = nil
    #expect(writer.composeWays.isEmpty)
  }

  /// A picture that is added or described changes no text.
  @Test func theDraftWhosePicturesWereChangedLastIsTheLast() async throws {
    let composer = ComposerPicturesTests()
    let writer = try await composer.writer()
    composer.backend.texts.setAge(60)
    let model = await composer.open(writer)
    model.text = "look"
    model.keepDraft()
    await writer.drafts.written()
    composer.backend.texts.setAge(30)
    let answer = DraftPlace.reply(to: ComposerPicturesTests.post.id)
    writer.saveDraft("half an answer", at: answer)
    await writer.readLastDraft()
    #expect(writer.fan.lastDraft == answer)
    await model.addPictures(ComposerPicturesTests.picks(1))
    await writer.readLastDraft()
    #expect(writer.fan.lastDraft == .newPost)
  }

  private func apart(_ one: CGPoint, _ other: CGPoint) -> CGFloat { hypot(one.x - other.x, one.y - other.y) }
}
