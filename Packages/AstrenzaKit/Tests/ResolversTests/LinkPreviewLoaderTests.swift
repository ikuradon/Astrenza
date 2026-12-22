import Foundation
import HTTPFetch
import ResolverCore
import Testing

@testable import Resolvers

struct LinkPreviewLoaderTests {
  static let page = "https://example.com/page"

  static func loader(_ answer: Result<HTTPSResource, HTTPSLoadError>) -> LinkPreviewLoader {
    LinkPreviewLoader { _ throws(HTTPSLoadError) in try answer.get() }
  }

  @Test func anHTMLPageGivesItsOpenGraphPreview() async {
    let html = #"<head><meta property="og:title" content="Title"><meta property="og:image" content="/i.png"></head>"#
    let loader = Self.loader(.success(HTTPSResource(body: Data(html.utf8), mediaType: "text/html")))
    #expect(
      await loader.preview(Self.page) == .read(LinkPreview(title: "Title", image: "https://example.com/i.png")))
  }

  /// A shortened link's page names its image relative to itself.
  @Test func aRelativeImageBelongsToThePageARedirectLedTo() async {
    let html = #"<head><meta property="og:image" content="/i.png"></head>"#
    let loader = Self.loader(
      .success(
        HTTPSResource(
          body: Data(html.utf8), mediaType: "text/html", url: URL(string: "https://blog.example.org/post"))))
    #expect(await loader.preview(Self.page) == .read(LinkPreview(title: nil, image: "https://blog.example.org/i.png")))
  }

  @Test func whatIsNotHTMLHasNoPreview() async {
    let loader = Self.loader(.success(HTTPSResource(body: Data("<title>x</title>".utf8), mediaType: "image/png")))
    #expect(await loader.preview(Self.page) == .read(nil))
    #expect(await Self.loader(.failure(.network)).preview("http://example.com/page") == .read(nil))
  }

  @Test func onlyAMissingAnswerIsAskedAgain() async {
    for error in [HTTPSLoadError.network, .timedOut, .status(503), .status(429)] {
      #expect(await Self.loader(.failure(error)).preview(Self.page) == .failed, "\(error)")
    }
    for error in [HTTPSLoadError.redirectRefused, .notAPublicHost, .status(404), .tooLarge, .notHTTPS] {
      #expect(await Self.loader(.failure(error)).preview(Self.page) == .read(nil), "\(error)")
    }
  }
}
