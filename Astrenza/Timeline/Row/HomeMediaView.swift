import CoreGraphics
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources

/// A post's media (decision 0002, "Content-sized rows"): a frame whose height is the row layout's media key
/// (`HomeMediaLayout`) at the column's width, and the boxes and tiles drawn inside it. The frame's height is the key's
/// at the column's width (`HomeMediaGeometry.frameHeight`), so nothing drawn in it, a picture loaded or evicted, a badge
/// or the "+N" tile, can change its height: only a change of the key can, which the timeline declares. While pictures wait
/// for a tap (`ResolverDisplay.waitsForTap`), a button over the frame loads them (R7); a picture on disk shows without the
/// tap, once its cache read ends: until then the button shows, an overlay, so the frame keeps its size. A tap on a picture
/// or a video opens the full-screen viewer (`MediaViewerOverlay`); only there a video loads and plays.
struct HomeMediaView: View {
  let post: HomePost
  let media: [HomeMedia]
  /// The row it is in, when it is not the post's own.
  var row: EventID?
  /// The frame's key, when it is not the row's (a quote card's note: `HomeQuoteLayout.note`).
  var layout: HomeMediaLayout?
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.rowLook) private var look
  @Environment(\.draftPictures) private var drafted

  static let cornerRadius: CGFloat = 8
  /// Under a load button's white label, as the badges: it lies on any colours a blurhash has.
  static let buttonTint = Color(white: 0.15).opacity(0.75)

  var body: some View {
    if let layout = layout ?? HomeTimelineSource.layout(of: post).media {
      let display = ResolverDisplay.shared
      let use = HomeMedia.use(count: media.count)
      let waiting = HomeMedia.waitingForTap(
        media, ready: { !waitsForTap($0, $1) }, loadable: HomeTimelineSource.isLoadable)
      let shown = Array(media.prefix(HomeMediaLayout.shownTiles))
      // Where the full-screen viewer's picture comes from and goes back to.
      let place = MediaPlace(row: row ?? post.id, post: post.id)
      HomeMediaTileLayout(layout: layout, media: media, scale: look.pictures.scale) {
        ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
          let more = index == shown.count - 1 ? HomeMediaGeometry.hiddenCount(media.count) : 0
          let tile = HomeMediaTile(
            item: item, use: use, picture: item.isVideo ? nil : picture(item.url, use),
            isComing: !item.isVideo && !isDrafted(item.url) && !waitsForTap(item.url, use)
              && display.isComing(item.url, use),
            blurhash: post.blurhash(of: item),
            size: post.pictureSize(of: item), more: more,
            cornerRadius: media.count == 1 ? Self.cornerRadius : 0)
          if let viewer = MediaViewerItem(media: media, tapped: index, plays: more == 0, place: place) {
            // A plain button, as the avatar: a gesture of its own could hold the list's pan back. A tap on a picture
            // that waits loads all that do, as the button over the frame does; a tap on a video asks for that video
            // alone.
            Button {
              let loaded = item.loadedByTap(waiting, use)
              for job in loaded { actions.perform(.load(job)) }
              if loaded.isEmpty { actions.openMedia(viewer.knowing(post)) }
            } label: {
              // Clipping cuts only what is drawn: what a long picture has outside its box would still keep the taps from
              // the text above it, and VoiceOver would get its whole frame.
              tile.opacity(MediaBoxes.shared.hasLent(index, of: place) ? 0 : 1)
                .contentShape([.interaction, .accessibility], Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.spokenLabel)
            .saysPictureIsComing(tile.isComing, item.url, use, isPartly: tile.long != nil)
            .accessibilityIdentifier("row.media")
            .background {
              if let address = item.pictureAddress, !isDrafted(address) {
                PressAnchor(
                  part: .picture(
                    PressedPicture(
                      address: address, item: viewer, post: post,
                      waiting: waiting.contains(.image(address, use)) ? waiting : [])))
              }
            }
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
      .background { MediaPlaceMark(place: place, layout: layout, media: media) }
      .overlay {
        if !waiting.isEmpty {
          Button {
            for job in waiting { actions.perform(.load(job)) }
          } label: {
            Label("Load", systemImage: "arrow.down.circle").font(.footnote).lineLimit(1)
          }
          .buttonStyle(.borderedProminent).tint(Self.buttonTint)
        }
      }
    }
  }

  private func isDrafted(_ url: String) -> Bool { drafted?.addresses.contains(url) == true }

  private func waitsForTap(_ url: String, _ use: ImageUse) -> Bool {
    let display = ResolverDisplay.shared
    guard !isDrafted(url) else { return false }
    return display.waitsForTap(url, use) || drafted?.typed.contains(url) == true && display.image(url, use) == nil
  }

  private func picture(_ url: String, _ use: ImageUse) -> DecodedImage? {
    isDrafted(url) ? drafted?.images[url] : ResolverDisplay.shared.image(url, use)
  }
}

/// The pictures of posts that are still being written. The attached ones are on this device alone: nothing is asked for
/// the addresses the posts have for them so far.
struct DraftPictureSet {
  var addresses: Set<String> = []
  /// Those whose address stands in the text. Their sites would hear of a post that may never go out, so each waits for a
  /// tap.
  var typed: Set<String> = []
  /// By address; none for one whose file cannot be read.
  var images: [String: DecodedImage] = [:]
}

extension EnvironmentValues {
  @Entry var draftPictures: DraftPictureSet?
}

/// One box or tile: its picture cropped into it, else its blurhash, else grey; a video's play symbol; the badges,
/// overlays of a fixed font that size nothing: "ALT" bottom right when `imeta alt` names one, and on the last tile of a
/// grid with more items than tiles, that tile's picture blurred under "+N".
private struct HomeMediaTile: View {
  let item: HomeMedia
  let use: ImageUse
  let picture: DecodedImage?
  /// The picture is on its way.
  let isComing: Bool
  let blurhash: Blurhash?
  let size: PictureSize?
  /// Items not shown, counted on this tile (zero: none).
  let more: Int
  /// A single box rounds its own corners (it may be narrower than the frame); a grid's frame rounds the tiles'.
  let cornerRadius: CGFloat
  @Environment(\.colorSchemeContrast) private var contrast

  /// The width over the height of a picture alone in its post that is too long for any box. In a grid nearly every picture
  /// is cut: a sign that is always there says nothing.
  var long: CGFloat? {
    guard cornerRadius > 0, more == 0, let picture,
      let size = PictureSize(scaling: picture.sourceWidth, picture.sourceHeight), HomeMediaLayout.isLong(size)
    else { return nil }
    return CGFloat(size.width) / CGFloat(size.height)
  }

  var body: some View {
    Rectangle()
      .fill(Color.gray.opacity(0.2))
      .overlay {
        // The number of those not shown has the planet's place.
        ComingPicture(
          url: item.url, use: use, isThere: picture != nil, isComing: isComing && more == 0,
          isOnPicture: blurhash != nil
        ) {
          if let picture {
            if more > 0, let tiny = HomeMediaBlur.shared.tiny(item.url, picture) {
              Image(decorative: tiny, scale: 1).resizable().interpolation(.medium).scaledToFill()
            } else {
              Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
            }
          }
        } standIn: {
          HomeBlurredPicture(blurhash: blurhash, size: size)
        }
        // A cell that shows another row next starts anew.
        .id(item.url)
      }
      .clipped()
      .overlay {
        if item.isVideo, more == 0 {
          Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white.opacity(0.9))
            .padding(12).background(Color(white: 0.15).opacity(0.5), in: Circle())
        }
      }
      .overlay {
        if more > 0 {
          Color.black.opacity(0.4)
          Text(verbatim: "+\(more)").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            .accessibilityLabel("\(more) more")
        }
      }
      .overlay {
        // Its outer half is cut away below.
        if let long {
          CutLine(long: long, cornerRadius: cornerRadius)
            .stroke(Color.primary.opacity(contrast == .increased ? 0.7 : 0.45), lineWidth: 2)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if item.alt != nil, more == 0 { HomeMediaBadge(text: "ALT") }
      }
      .clipShape(PictureOutline(long: long, cornerRadius: cornerRadius))
  }
}

/// A picture that is not there yet, blurred, as far as anybody said how it looks. It is cropped as the picture will be
/// when its size is known, else it fills the box.
struct HomeBlurredPicture: View {
  let blurhash: Blurhash?
  let size: PictureSize?

  var body: some View {
    if let blurred = blurhash.flatMap(HomeMediaBlur.shared.placeholder) {
      let blurred = Image(decorative: blurred, scale: 1).resizable().interpolation(.high)
      if let size {
        blurred.aspectRatio(min(max(CGFloat(size.width) / CGFloat(size.height), 0.1), 10), contentMode: .fill)
      } else {
        blurred
      }
    }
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

/// The media frame: the part `scale` of the width it is offered, the key's height at that width
/// (`HomeMediaGeometry.frameHeight`) whatever height it is offered and whatever its tiles draw; the tiles placed at
/// `HomeMediaGeometry.tiles` inside it. Not an aspect ratio: a stacked pair's frame adds a gap of fixed points to its
/// rows.
private struct HomeMediaTileLayout: Layout {
  let layout: HomeMediaLayout
  let media: [HomeMedia]
  let scale: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.replacingUnspecifiedDimensions().width * scale
    return CGSize(width: width, height: HomeMediaGeometry.frameHeight(layout, media: media, width: width))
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

  /// The frame's height at the column's `width`: a single picture's at its aspect up to the cap height, so a taller
  /// one takes the cap height and a narrower box; a single video's at its own aspect (its rule before the rows sized to
  /// content); a grid's 16:9; a stacked pair's both rows and the gap between them, up to the cap height.
  static func frameHeight(_ layout: HomeMediaLayout, media: [HomeMedia], width: CGFloat) -> CGFloat {
    let cap = width * 100 / CGFloat(HomeMediaLayout.capAspect)
    switch layout {
    case .single(let aspect):
      let isVideo = media.first?.isVideo ?? false
      return width * 100 / CGFloat(isVideo ? aspect : max(aspect, HomeMediaLayout.capAspect))
    case .grid(_, let stacked?): return min(width * CGFloat(stacked) / 100 + gap, cap)
    case .grid: return width / TimelineLayoutPolicy.mediaGridAspect
    }
  }

  /// The media frame's height in a column 100 pt wide (`nil`: the post shows no media frame). A key change that keeps it
  /// changes only a box's width (a single picture at most `capAspect` wide keeps the cap height): the timeline still
  /// declares it, but the row's height stays.
  static func columnHeight(of post: HomePost) -> CGFloat? {
    guard let layout = HomeTimelineSource.layout(of: post).media, case .media(let media) = post.body else { return nil }
    return frameHeight(layout, media: media, width: 100)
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
      // Two rows at the column's width, each as tall as its clamped picture is at that width, in proportion when
      // capped: the key keeps the frame taller than the gap, so both rows have a height.
      guard let rows = HomeMediaLayout.stackedRows(media) else { return [CGRect(origin: .zero, size: size)] }
      let both = max(height - gap, 0)
      let top = both * CGFloat(rows[0] / (rows[0] + rows[1]))
      return [
        CGRect(x: 0, y: 0, width: width, height: top),
        CGRect(x: 0, y: top + gap, width: width, height: both - top),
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
