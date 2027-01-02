import AudioToolbox
import Foundation
import NostrKit

/// The short sounds of what was done here (docs/spec.md, "Gestures and feedback"): off until "Sounds" is switched on. The
/// app computes them itself. iOS plays them as sounds of the system: music goes on under them, and they are silent when
/// the iPhone is. The app's audio session, which the videos use, has no part in it.
enum ActionSound: String, CaseIterable, Sendable {
  case sent, reaction, repost, pull

  /// What was signed and handed over; nil for everything that has no sound, such as a reaction taken back.
  init?(for event: Event) {
    switch event.kind {
    case 6, 16: self = .repost
    case 7: self = .reaction
    default: return nil
    }
  }

  /// A test hears them instead of the iPhone.
  struct Player: Sendable {
    let isOn: @MainActor @Sendable () -> Bool
    let play: @MainActor @Sendable (ActionSound) -> Void
  }

  @TaskLocal static var player = Player(
    isOn: { AppPreferences.shared.sounds }, play: { sound in Task { await ActionSounds.shared.play(sound) } })

  @MainActor func play() {
    let player = Self.player
    if player.isOn() { player.play(self) }
  }
}

/// How they sound: soft tones that glide and fade.
extension ActionSound {
  private struct Tone {
    /// In hertz, where it begins and where it ends.
    let from: Double
    let to: Double
    /// In seconds.
    let start: Double
    let length: Double
  }

  static let rate = 44_100
  private static let level = 0.22

  private var tones: [Tone] {
    switch self {
    // Two steps up, and away.
    case .sent:
      [Tone(from: 659, to: 659, start: 0, length: 0.16), Tone(from: 988, to: 988, start: 0.08, length: 0.24)]
    // A bubble.
    case .reaction: [Tone(from: 620, to: 1_180, start: 0, length: 0.13)]
    // There and back again.
    case .repost:
      [
        Tone(from: 587, to: 587, start: 0, length: 0.12), Tone(from: 880, to: 880, start: 0.07, length: 0.12),
        Tone(from: 587, to: 587, start: 0.14, length: 0.18),
      ]
    // A latch.
    case .pull: [Tone(from: 420, to: 300, start: 0, length: 0.07)]
    }
  }

  /// One channel.
  var samples: [Int16] {
    let end = tones.map { $0.start + $0.length }.max() ?? 0
    var sum = [Double](repeating: 0, count: Int(end * Double(Self.rate)))
    for tone in tones {
      let first = Int(tone.start * Double(Self.rate))
      let count = Int(tone.length * Double(Self.rate))
      var phase = 0.0
      for index in 0..<count where first + index < sum.count {
        let done = Double(index) / Double(count)
        phase += 2 * .pi * (tone.from + (tone.to - tone.from) * done) / Double(Self.rate)
        // It begins and ends at nothing: an edge would click.
        let rise = min(1, Double(index) / (0.004 * Double(Self.rate)))
        let fall = pow(1 - done, 2)
        sum[first + index] += (sin(phase) + 0.25 * sin(2 * phase)) * rise * fall
      }
    }
    return sum.map { Int16(max(-1, min(1, $0 * Self.level)) * Double(Int16.max)) }
  }

  /// As a WAV file.
  var file: Data {
    let samples = samples
    var file = Data()
    func add(_ text: String) { file.append(contentsOf: text.utf8) }
    func add<Number: FixedWidthInteger>(_ number: Number) {
      withUnsafeBytes(of: number.littleEndian) { file.append(contentsOf: $0) }
    }
    let size = UInt32(samples.count * 2)
    add("RIFF")
    add(36 + size)
    add("WAVEfmt ")
    add(UInt32(16))
    // Plain numbers, one channel.
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(Self.rate))
    add(UInt32(Self.rate * 2))
    add(UInt16(2))
    add(UInt16(16))
    add("data")
    add(size)
    for sample in samples { add(sample) }
    return file
  }
}

/// Hands them to iOS, which takes a sound from a file only. Away from the main actor: the first time it makes one.
private actor ActionSounds {
  static let shared = ActionSounds()
  private var ids: [ActionSound: SystemSoundID] = [:]

  func play(_ sound: ActionSound) {
    guard let id = ids[sound] ?? load(sound) else { return }
    AudioServicesPlaySystemSound(id)
  }

  private func load(_ sound: ActionSound) -> SystemSoundID? {
    let place = FileManager.default.temporaryDirectory.appending(path: "sound-\(sound.rawValue).wav")
    var id = SystemSoundID()
    guard (try? sound.file.write(to: place, options: .atomic)) != nil,
      AudioServicesCreateSystemSoundID(place as CFURL, &id) == kAudioServicesNoError
    else { return nil }
    ids[sound] = id
    return id
  }
}
