import Foundation

@testable import Astrenza

extension ProfileWorkloadSimulation {
  struct Tally: CustomStringConvertible {
    var frames = 0
    var late = 0
    var removed = 0
    var resolved = 0
    var headerResolves = 0
    var pages = 0
    var appended = 0
    var failedPages = 0
    var bioOpens = 0
    var bioCloses = 0
    /// "more" or "less" asked while the list decelerated.
    var bioDuringMomentum = 0
    /// Bio changes that applied while the header was not the anchor (the header grew or shrank above it).
    var bioAboveAnchor = 0
    var momentums = 0
    var pillTaps = 0
    /// Pill taps (the last showing of what waits included) whose removals leave the rows too short for the offset, kept
    /// with end space (`removalsShortenTheContent()`).
    var pillTapsAtTheEnd = 0
    var waitingFrames = 0
    var endTaps = 0
    var mobileDataFrames = 0
    var headerLoadTaps = 0
    var emptyOpens = 0
    var holes = 0
    var holesDuringMomentum = 0
    var gapRows = 0
    var gapTaps = 0
    var gapPosts = 0
    var gapFailures = 0
    /// Post rows whose height change a batch declared (a link card or a media box that resolved), and of those the
    /// media boxes' (a single picture without `imeta dim` that learned its size).
    var growths = 0
    var mediaGrowths = 0

    var description: String {
      "frames \(frames) late \(late) removed \(removed) resolved \(resolved) header resolves \(headerResolves) "
        + "pages \(pages) (posts \(appended), failed \(failedPages)) bio opens \(bioOpens) closes \(bioCloses) "
        + "(above the anchor \(bioAboveAnchor), during a momentum \(bioDuringMomentum)) momentums \(momentums) "
        + "pill taps \(pillTaps) (at the end \(pillTapsAtTheEnd)) waiting frames \(waitingFrames) end taps \(endTaps) mobile data frames \(mobileDataFrames) "
        + "header load taps \(headerLoadTaps) empty opens \(emptyOpens) holes \(holes) (during a momentum "
        + "\(holesDuringMomentum)) gap rows \(gapRows) gap taps \(gapTaps) (posts \(gapPosts), failed \(gapFailures)) growths \(growths) "
        + "(media \(mediaGrowths))"
    }
  }
}
