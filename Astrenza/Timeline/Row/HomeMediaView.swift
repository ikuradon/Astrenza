import CoreGraphics
import HTTPFetch
import HomeTimeline
import ResolverCore
import SwiftUI
import TimelineSources

/// A post's media (decision 0002, "Content-sized rows"): a frame whose height is the row layout's media key
/// (`HomeMediaLayout`) at the column's width, and the boxes and tiles drawn inside it. The frame is an aspect at the
/// column's width (`HomeMediaGeometry.frameAspect`), so nothing drawn in it, a picture loaded or evicted, a badge or the
/// "+N" tile, can change its height: only a change of the key can, which the timeline declares. In mobile data mode,
/// while a picture is not loaded, a button over the frame loads them (R7); a picture on disk shows without the tap, once
/// its cache read ends: until then the button shows, an overlay, so the frame keeps its size. A tap on a picture opens
/// the full-screen viewer (`MediaViewerOverlay`).
struct HomeMediaView: View {
  let post: HomePost
  let media: [HomeMedia]
  @Environment(\.timelineRowActions) private var actions

  static let cornerRadius: CGFloat = 8

  var body: some View {
    if let layout = HomeTimelineSource.layout(of: post).media {
      let display = ResolverDisplay.shared
      let use = HomeMedia.use(count: media.count)
      let waiting = HomeMedia.waitingForTap(
        media, ready: { display.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
      let shown = Array(media.prefix(HomeMediaLayout.shownTiles))
      Color.clear
        .aspectRatio(HomeMediaGeometry.frameAspect(layout, media: media), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay {
          HomeMediaTileLayout(layout: layout, media: media) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
              let tile = HomeMediaTile(
                item: item, picture: item.isVideo ? nil : display.image(item.url, use),
                more: index == shown.count - 1 ? HomeMediaGeometry.hiddenCount(media.count) : 0,
                tall: media.count == 1 && HomeMediaLayout.isTall(post.singlePictureSize),
                cornerRadius: media.count == 1 ? Self.cornerRadius : 0)
              if let viewer = MediaViewerItem(media: media, tapped: index) {
                // A plain button, as the avatar: a gesture of its own could hold the list's pan back. In mobile data
                // mode, while pictures wait, the tap loads them, as the button over the frame does.
                Button {
                  if display.mobileData, !waiting.isEmpty {
                    for job in waiting { actions.perform(.load(job)) }
                  } else {
                    actions.openMedia(viewer)
                  }
                } label: {
                  tile
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.alt ?? "Picture")
                .accessibilityIdentifier("row.media")
              } else {
                // A video: no player yet, so no tap.
                tile
              }
            }
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .overlay {
          if display.mobileData, !waiting.isEmpty {
            Button {
              for job in waiting { actions.perform(.load(job)) }
            } label: {
              Label("Load", systemImage: "arrow.down.circle").font(.footnote).lineLimit(1)
            }
            .buttonStyle(.bordered)
          }
        }
    }
  }
}

/// One box or tile: its picture cropped into it, else a placeholder; a video's play symbol; the badges, overlays of a
/// fixed font that size nothing: "ALT" bottom right when `imeta alt` names one, "tall" bottom left on a picture taller
/// than its box, and on the last tile of a grid with more items than tiles, that tile's picture blurred under "+N".
private struct HomeMediaTile: View {
  let item: HomeMedia
  let picture: DecodedImage?
  /// Items not shown, counted on this tile (zero: none).
  let more: Int
  let tall: Bool
  /// A single box rounds its own corners (it may be narrower than the frame); a grid's frame rounds the tiles'.
  let cornerRadius: CGFloat

  var body: some View {
    Rectangle()
      .fill(Color.gray.opacity(0.2))
      .overlay {
        if let picture {
          if more > 0, let tiny = HomeMediaBlur.shared.tiny(item.url, picture) {
            Image(decorative: tiny, scale: 1).resizable().interpolation(.medium).scaledToFill()
          } else {
            Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
          }
        }
      }
      .clipped()
      .overlay {
        if item.isVideo, more == 0 {
          Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.9))
        }
      }
      .overlay {
        if more > 0 {
          Color.black.opacity(0.4)
          Text(verbatim: "+\(more)").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            .accessibilityLabel("\(more) more")
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if item.alt != nil, more == 0 { HomeMediaBadge(text: "ALT") }
      }
      .overlay(alignment: .bottomLeading) {
        if tall { HomeMediaBadge(text: "tall") }
      }
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
  }
}

/// A small badge of a fixed font, so its size never follows Dynamic Type; it is an overlay and sizes nothing.
private struct HomeMediaBadge: View {
  let text: String

  var body: some View {
    Text(verbatim: text)
      .font(.system(size: 10, weight: .bold))
      .foregroundStyle(.white)
      .padding(.horizontal, 4)
      .padding(.vertical, 1)
      .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
      .padding(4)
  }
}

/// Places the tiles at `HomeMediaGeometry.tiles` inside the frame it is given (an overlay of the media frame), and
/// takes exactly that frame: it never sizes the row.
private struct HomeMediaTileLayout: Layout {
  let layout: HomeMediaLayout
  let media: [HomeMedia]

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let frames = HomeMediaGeometry.tiles(layout, media: media, in: bounds.size)
    for (index, subview) in subviews.enumerated() {
      let frame = index < frames.count ? frames[index] : .zero
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }
}

/// The media frame and the tiles inside it (decision 0002, "Content-sized rows"), from the row layout's media key and
/// the post's items: pure geometry, so the tests check it without drawing.
enum HomeMediaGeometry {
  /// The gap between tiles.
  static let gap = TimelineLayoutPolicy.mediaTileGap

  /// The frame's aspect (width over height) at the column's width: a single picture's at most the cap's, so a taller
  /// one takes the cap height and a narrower box; a single video's its own, at the column's width (its rule before the
  /// rows sized to content); a grid's 16:9; a stacked pair's as tall as both rows.
  static func frameAspect(_ layout: HomeMediaLayout, media: [HomeMedia]) -> CGFloat {
    switch layout {
    case .single(let aspect):
      let isVideo = media.first?.isVideo ?? false
      return CGFloat(isVideo ? aspect : max(aspect, HomeMediaLayout.capAspect)) / 100
    case .grid(_, let stacked?): return 100 / CGFloat(stacked)
    case .grid: return TimelineLayoutPolicy.mediaGridAspect
    }
  }

  /// The tiles' frames inside a frame of `size`, in content order.
  static func tiles(_ layout: HomeMediaLayout, media: [HomeMedia], in size: CGSize) -> [CGRect] {
    let width = size.width
    let height = size.height
    let half = (width - gap) / 2
    switch layout {
    case .single(let aspect):
      guard !(media.first?.isVideo ?? false), aspect < HomeMediaLayout.capAspect else {
        return [CGRect(origin: .zero, size: size)]
      }
      // Taller than the cap: the cap height, as wide as the aspect gives (half the column at the tallest box), left.
      return [CGRect(x: 0, y: 0, width: min(width, height * CGFloat(aspect) / 100), height: height)]
    case .grid(_, .some):
      // Two rows at the column's width, each as tall as its picture is at that width, in proportion when capped.
      let inverse = media.prefix(2).map { item in item.size.map { CGFloat($0.height) / CGFloat($0.width) } ?? 1 }
      guard inverse.count == 2 else { return [CGRect(origin: .zero, size: size)] }
      let total = inverse.reduce(0, +)
      let top = (height - gap) * inverse[0] / total
      return [
        CGRect(x: 0, y: 0, width: width, height: top),
        CGRect(x: 0, y: top + gap, width: width, height: height - gap - top),
      ]
    case .grid(let count, nil):
      switch count {
      case 2:
        return [
          CGRect(x: 0, y: 0, width: half, height: height), CGRect(x: half + gap, y: 0, width: half, height: height),
        ]
      case 3 where media.prefix(3).allSatisfy(\.isLandscape):
        // One large on top, two side by side below, each as wide for its height as the top one.
        let top = (height - gap) * 2 / 3
        let bottom = height - gap - top
        return [
          CGRect(x: 0, y: 0, width: width, height: top),
          CGRect(x: 0, y: top + gap, width: half, height: bottom),
          CGRect(x: half + gap, y: top + gap, width: half, height: bottom),
        ]
      case 3:
        let row = (height - gap) / 2
        return [
          CGRect(x: 0, y: 0, width: half, height: height),
          CGRect(x: half + gap, y: 0, width: half, height: row),
          CGRect(x: half + gap, y: row + gap, width: half, height: row),
        ]
      default:
        let row = (height - gap) / 2
        return [
          CGRect(x: 0, y: 0, width: half, height: row), CGRect(x: half + gap, y: 0, width: half, height: row),
          CGRect(x: 0, y: row + gap, width: half, height: row),
          CGRect(x: half + gap, y: row + gap, width: half, height: row),
        ]
      }
    }
  }

  /// The items a grid of `count` does not show, counted on its last tile: the last tile counts as not shown, so it is
  /// `count - 3` from five items on; none up to four.
  static func hiddenCount(_ count: Int) -> Int {
    count > HomeMediaLayout.shownTiles ? count - (HomeMediaLayout.shownTiles - 1) : 0
  }
}

/// The blurred picture of a grid's "+N" tile: a tiny downsample of its thumbnail, drawn scaled up, made once per
/// picture URL, so no blur filter runs while the list scrolls.
@MainActor
final class HomeMediaBlur {
  static let shared = HomeMediaBlur()

  /// The downsample's longer side, in pixels.
  static let side = 12
  /// The downsamples kept, the oldest made out first past `capacity` (each a few hundred bytes).
  static let capacity = 200
  private var made: [String: CGImage] = [:]
  private var order: [String] = []

  func tiny(_ url: String, _ picture: DecodedImage) -> CGImage? {
    if let known = made[url] { return known }
    guard let tiny = Self.downsample(picture.cgImage) else { return nil }
    made[url] = tiny
    order.append(url)
    if order.count > Self.capacity { made[order.removeFirst()] = nil }
    return tiny
  }

  static func downsample(_ image: CGImage) -> CGImage? {
    guard image.width > 0, image.height > 0 else { return nil }
    let scale = CGFloat(side) / CGFloat(max(image.width, image.height))
    let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
    let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
