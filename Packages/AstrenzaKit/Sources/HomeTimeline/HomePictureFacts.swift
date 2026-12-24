import NostrKit
import ResolverCore

/// What is known of a post's pictures before they are there, beyond what the post and its linked page say themselves
/// (decision 0002, "Media boxes" and "Blurhash"): the size a single picture's box and a link card take, a declared
/// change of the row's layout, and the blurhash a box draws, which is content only.
extension HomePost {
  /// The jobs of the pictures the row draws whose size or blurhash is still missing. A grid's frame needs no size.
  var unknownPictures: [ResolveJob] {
    if case .repost(_, _, let shown) = body { return shown?.unknownPictures ?? [] }
    var jobs: [ResolveJob] = []
    if case .media(let media) = body {
      let use = HomeMedia.use(count: media.count)
      let learning = resolved.mediaSize == nil ? learningMediaURL : nil
      jobs = media.prefix(HomeMediaLayout.shownTiles).filter { item in
        !item.isVideo && (item.url == learning || blurhash(of: item) == nil)
      }.map { .image($0.url, use) }
    }
    if let preview = resolved.linkPreview, let image = preview.image,
      preview.imageSize ?? resolved.linkPictureSize == nil || linkPictureBlurhash == nil
    {
      jobs.append(.image(image, .preview))
    }
    return jobs + (card?.post?.unknownPictures ?? [])
  }

  /// What the box of `item` draws until its picture is there: the post's own word goes first.
  public func blurhash(of item: HomeMedia) -> Blurhash? { item.blurhash ?? resolved.pictures[item.url]?.blurhash }

  /// The size of the picture in one box of the row's media, as far as it is known before the picture is there.
  public func pictureSize(of item: HomeMedia) -> PictureSize? {
    item.size ?? (item.url == learningMediaURL ? resolved.mediaSize : resolved.pictures[item.url]?.size)
  }

  /// What the link card's picture draws until it is there.
  public var linkPictureBlurhash: Blurhash? {
    resolved.linkPreview?.imageBlurhash ?? resolved.linkPreview?.image.flatMap { resolved.pictures[$0]?.blurhash }
  }

  /// Takes what is known of its pictures, each as far as neither the post nor the page says it.
  mutating func take(_ known: [String: PictureFacts]) {
    if let preview = resolved.linkPreview, let image = preview.image, let facts = known[image] {
      if preview.imageSize == nil { resolved.linkPictureSize = facts.size }
      if preview.imageBlurhash == nil, facts.blurhash != nil { resolved.pictures[image] = facts }
    }
    if let url = learningMediaURL, let facts = known[url] { resolved.mediaSize = facts.size }
    guard case .media(let media) = body else { return }
    for item in media.prefix(HomeMediaLayout.shownTiles) where item.blurhash == nil {
      if let facts = known[item.url], facts.blurhash != nil { resolved.pictures[item.url] = facts }
    }
  }
}

extension HomeResolveWindow {
  /// The pictures that `jobs` ask for and whose size or blurhash the posts do not know, in the posts' order: what the
  /// user's picture server is asked about ahead. One that is ready is among them only while its box still learns its
  /// size from it; the resolvers have it on the device and leave it out.
  public static func unknownPictures(
    of posts: [HomePost], in jobs: (visible: [ResolveJob], ahead: [ResolveJob])
  ) -> [String] {
    let wanted = Set(jobs.visible).union(jobs.ahead)
    return posts.flatMap(\.unknownPictures).filter(wanted.contains).compactMap { job in
      if case .image(let url, _) = job { url } else { nil }
    }
  }
}

extension HomeMaterializer {
  /// More is known of these pictures: a picture loaded, or the picture server knew of it before. It reaches the posts
  /// that show one as a link preview's picture, or in their media, as far as their page or event does not say it (`take`).
  /// The first size counts for this list's life, so that no row grows twice: a picture that was exchanged on its server
  /// is cropped into the box its earlier one had.
  mutating func learned(_ facts: [String: PictureFacts]) -> [EventID] {
    var news: [String: PictureFacts] = [:]
    for (url, said) in facts {
      let known = pictures[url]
      let all = PictureFacts(size: known?.size ?? said.size, blurhash: known?.blurhash ?? said.blurhash)
      if all != known { news[url] = all }
    }
    guard !news.isEmpty else { return [] }
    pictures.merge(news) { $1 }
    return updateShown { $0.take(news) }
  }
}
