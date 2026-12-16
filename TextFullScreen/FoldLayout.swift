import SwiftUI

/// Layout for a screen that folds, such as iPhone Duo's inner screen.
///
/// Stood half open like a tiny laptop (tabletop), the screen bends along a line across its middle.
/// Text drawn across that line is hard to read, so the big text moves to the upper half, which
/// faces the people in front, and the lower half, lying flat, is left for the text box and the
/// keyboard. Opened flat, folded shut, or on any other device, the text fills the whole screen.
extension GeometryProxy {
    /// How much of the height, from the top, the big text should fill: all of it, or on a screen
    /// half open in tabletop, just the part above the fold.
    ///
    /// The fold is read from the system's division region, which SwiftUI reports during layout,
    /// so the text re-fits in the same pass as the fold moves. Hinge updates aren't for layout.
    var heightAboveFold: CGFloat {
        if #available(iOS 27.1, macOS 27.1, visionOS 27.1, *) {
            let fold = reservedRegions(kind: .division).first { region in
                // Across the screen (wider than tall), with room above it for the text
                region.isActive && region.frame.width > region.frame.height
                    && region.frame.minY > size.height * 0.25 && region.frame.minY < size.height
            }
            if let fold { return fold.frame.minY }
        }
        return size.height
    }
}
