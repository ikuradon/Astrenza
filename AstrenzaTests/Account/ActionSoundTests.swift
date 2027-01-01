import AVFAudio
import Testing

@testable import Astrenza

/// The sounds of what was done (docs/spec.md, "Gestures and feedback").
@MainActor @Suite(.hangCap)
struct ActionSoundTests {
  private final class Heard { var sounds: [ActionSound] = [] }

  @Test(arguments: ActionSound.allCases)
  func aSoundIsShortAndSoftAndDoesNotClick(_ sound: ActionSound) throws {
    let samples = sound.samples.map { abs(Int($0)) }
    #expect((3_000..<16_000).contains(try #require(samples.max())))
    #expect(try #require(samples.first) < 100 && #require(samples.last) < 100)
    let file = try AVAudioPlayer(data: sound.file)
    #expect(file.duration > 0.05 && file.duration < 0.5 && file.numberOfChannels == 1)
  }

  /// Nothing sounds until it is switched on, nor when something is taken back.
  @Test func whatIsGivenSounds() async throws {
    let writing = AccountWriterTests()
    let writer = try await writing.writer()
    let post = AccountWriterTests.post.id
    let heard = Heard()
    let preferences = AppPreferences(store: MemoryPreferences())
    let player = ActionSound.Player(isOn: { preferences.sounds }, play: { heard.sounds.append($0) })
    await ActionSound.$player.withValue(player) {
      await writer.toggleReaction(to: post)
      writing.store.add(await writing.sync.published)
      #expect(heard.sounds.isEmpty)
      preferences.sounds = true
      await writer.toggleReaction(to: post)
      #expect(heard.sounds.isEmpty && !writing.activity.isReacted(post))
      writing.store.add(await writing.sync.published)
      await writer.toggleReaction(to: post)
      await writer.repost(post)
      #expect(heard.sounds == [.reaction, .repost])
      let composer = ComposerModel(writer: writer, place: .newPost)
      await composer.open()
      composer.text = "hello"
      await composer.post()
      #expect(heard.sounds == [.reaction, .repost, .sent])
    }
  }
}
