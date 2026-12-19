import HTTPFetch
import SwiftUI
import TimelineSpikeKit

/// The synthetic rows' media boxes, sized before anything loads: one box from `imeta dim` or a fixed aspect, or a fixed
/// grid (the home rows size theirs to content, `HomeMediaView`). A loaded picture is cropped into its cell: it never
/// sizes the box.
struct MediaBox: View {
  let media: MediaAttachment
  let resolved: Bool
  /// The loaded pictures, by cell; a cell without one draws the placeholder.
  var pictures: [DecodedImage?] = []

  var body: some View {
    switch media {
    case .single(let kind, let dim):
      cell(symbol: kind == .video ? "play.rectangle.fill" : "photo.fill", index: 0)
        .aspectRatio(TimelineLayoutPolicy.mediaAspect(kind: kind, dim: dim), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    case .gallery(let count):
      Color.clear
        .aspectRatio(TimelineLayoutPolicy.galleryAspect(count: count), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay { grid(count: count) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
  }

  /// A media cell: the box never depends on the loaded content, which is cropped to fit.
  private func cell(symbol: String, index: Int) -> some View {
    let picture = index < pictures.count ? pictures[index] : nil
    return Rectangle()
      .fill(resolved ? Color.teal.opacity(0.35) : Color.gray.opacity(0.2))
      .overlay {
        if let picture {
          Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
        } else if resolved {
          Image(systemName: symbol).resizable().scaledToFill().padding(24).foregroundStyle(.white.opacity(0.8))
        }
      }
      .clipped()
  }

  @ViewBuilder
  private func grid(count: Int) -> some View {
    let symbol = "photo.fill"
    switch count {
    case 2:
      HStack(spacing: 2) {
        cell(symbol: symbol, index: 0)
        cell(symbol: symbol, index: 1)
      }
    case 3:
      HStack(spacing: 2) {
        cell(symbol: symbol, index: 0)
        VStack(spacing: 2) {
          cell(symbol: symbol, index: 1)
          cell(symbol: symbol, index: 2)
        }
      }
    default:
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          cell(symbol: symbol, index: 0)
          cell(symbol: symbol, index: 1)
        }
        HStack(spacing: 2) {
          cell(symbol: symbol, index: 2)
          cell(symbol: symbol, index: 3)
        }
      }
    }
  }
}
