import AstrenzaCore
import Foundation
import ResolverCore

/// What the server says of a linked page (`GET /v1/preview`). It is as untrusted as the page itself.
public struct MediaServerPreview: Hashable, Sendable {
  public enum Finding: Hashable, Sendable {
    case card(LinkPreview)
    /// The page was read and names nothing, or there is none.
    case nothing
    /// The site did not let the server read it, so nobody knows. The phone may ask the site itself.
    case notRead
  }

  public let finding: Finding
  /// How long the server would say the same, between half a minute and a day whatever it says.
  public let holds: Interval

  private struct Answer: Decodable {
    let status: String
    let keep: Int64?
    let card: Card?
  }

  private struct Card: Decodable {
    let title: String?
    let text: String?
    let image: Image?
    /// As the page has it. A server from before there was one says nothing of it.
    let published: String?
  }

  private struct Image: Decodable {
    let url: String?
    let width: Int?
    let height: Int?
    let blurhash: String?
  }

  /// Nil when the answer is not a preview server's. A word this version does not know, and a card without anything to
  /// show, are a page that was not read.
  public init?(_ body: Data) {
    guard let answer = try? JSONDecoder().decode(Answer.self, from: body) else { return nil }
    holds = .seconds(min(max(answer.keep ?? 3_600, 30), 86_400))
    finding =
      switch answer.status {
      case "ok": answer.card.flatMap(Self.preview).map(Finding.card) ?? .notRead
      case "none": .nothing
      default: .notRead
      }
  }

  private static func preview(_ card: Card) -> LinkPreview? {
    let size = card.image?.width.flatMap { width in
      card.image?.height.flatMap { PictureSize(width: width, height: $0) }
    }
    return .readElsewhere(
      title: card.title, description: card.text, image: card.image?.url, imageSize: size,
      imageBlurhash: card.image?.blurhash.flatMap(Blurhash.init), published: card.published)
  }
}
