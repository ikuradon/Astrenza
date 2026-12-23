import HomeTimeline
import NaturalLanguage
import Synchronization

/// The device's own language recogniser: nothing leaves the device, and nothing is downloaded for it. It gets no hints:
/// told which languages to expect, it finds them everywhere.
public final class DeviceLanguageGuesser: LanguageGuesser {
  /// Made at the first guess: it loads its model, and most timelines ask for no language.
  private let recogniser = Mutex<NLLanguageRecognizer?>(nil)

  public init() {}

  public func guess(_ text: String) -> (language: String, confidence: Double)? {
    recogniser.withLock { kept in
      let recogniser = kept ?? NLLanguageRecognizer()
      kept = recogniser
      recogniser.reset()
      recogniser.processString(text)
      return recogniser.languageHypotheses(withMaximum: 1).first.map { ($0.key.rawValue, $0.value) }
    }
  }

  /// The languages a timeline can be asked for: those the recogniser or their script tells. Persian is not among them:
  /// it is taken for Arabic or Urdu.
  public static let languages: Set<String> = [
    "am", "ar", "bg", "bn", "bo", "ca", "cs", "da", "de", "el", "en", "es", "fi", "fr", "gu", "he", "hi", "hr", "hu",
    "hy", "id", "it", "ja", "ka", "kk", "km", "kn", "ko", "lo", "ml", "mn", "mr", "ms", "my", "nb", "nl", "or", "pa",
    "pl", "pt", "ro", "ru", "si", "sk", "sv", "ta", "te", "th", "tr", "uk", "ur", "vi", "zh",
  ]
}
