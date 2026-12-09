import SwiftUI
import TimelineSpikeKit

/// Media boxes sized before anything loads: one box from `imeta dim` or a fixed aspect, or a fixed grid (also the home
/// timeline's media placeholders).
struct MediaBox: View {
  let media: MediaAttachment
  let resolved: Bool

  var body: some View {
    switch media {
    case .single(let kind, let dim):
      cell(symbol: kind == .video ? "play.rectangle.fill" : "photo.fill")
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
  private func cell(symbol: String) -> some View {
    Rectangle()
      .fill(resolved ? Color.teal.opacity(0.35) : Color.gray.opacity(0.2))
      .overlay {
        if resolved {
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
        cell(symbol: symbol)
        cell(symbol: symbol)
      }
    case 3:
      HStack(spacing: 2) {
        cell(symbol: symbol)
        VStack(spacing: 2) {
          cell(symbol: symbol)
          cell(symbol: symbol)
        }
      }
    default:
      VStack(spacing: 2) {
        HStack(spacing: 2) {
          cell(symbol: symbol)
          cell(symbol: symbol)
        }
        HStack(spacing: 2) {
          cell(symbol: symbol)
          cell(symbol: symbol)
        }
      }
    }
  }
}
