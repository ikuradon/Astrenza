import Foundation

// What of the pictures is on the disk (docs/spec.md, "Storage"). What is decoded in memory stays: a row that shows a
// picture goes on showing it.
extension ImageCache {
  /// The bytes the pictures take on the disk.
  public func diskSize() async -> Int { await disk?.size() ?? 0 }

  /// Deletes every picture on the disk.
  public func deletePictures() async { await disk?.clear() }

  /// Other limits, which count at once.
  public func setLimits(_ limits: PictureLimits) async { await disk?.setLimits(limits) }

  /// Deletes the pictures not shown for longer than the limit.
  public func deleteUnused() async { await disk?.trim(now: Date()) }
}
