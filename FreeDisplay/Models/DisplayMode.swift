import Foundation
import CoreGraphics

/// Represents a single display mode (resolution + refresh rate + HiDPI flag).
struct DisplayMode: Identifiable, Equatable {
    /// Unique identifier: IODisplayModeID. Mode IDs are per display: the same number means a
    /// different mode (or nothing) on another display.
    let id: Int32
    /// Logical width in points
    let width: Int
    /// Logical height in points
    let height: Int
    /// Physical pixel width (HiDPI: 2× logical)
    let pixelWidth: Int
    /// Physical pixel height
    let pixelHeight: Int
    /// Refresh rate in Hz (0 means display default, shown as 60)
    let refreshRate: Double
    /// Whether this is a HiDPI (Retina) scaled mode
    let isHiDPI: Bool
    /// Raw IODisplayModeID for CGConfigureDisplayWithDisplayMode (same as id)
    var ioDisplayModeID: Int32 { id }

    init(_ mode: CGDisplayMode) {
        id = mode.ioDisplayModeID
        width = mode.width
        height = mode.height
        pixelWidth = mode.pixelWidth
        pixelHeight = mode.pixelHeight
        refreshRate = mode.refreshRate
        isHiDPI = mode.pixelWidth > mode.width
    }

    /// Same logical size, pixel size and refresh rate, whatever the mode ID. A re-enumerated
    /// mode list (an adapter retraining the link, a reconnect) can renumber the modes, so an
    /// ID alone may now name a different mode.
    func hasSameTiming(as other: DisplayMode) -> Bool {
        width == other.width && height == other.height
            && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
            && abs(refreshRate - other.refreshRate) < 0.01
    }

    // MARK: - Display strings

    var resolutionString: String {
        "\(width)×\(height)"
    }

    var refreshRateString: String {
        guard refreshRate > 0 else { return "-- Hz" }
        // Displays list 60 and 59.94 Hz (also 50/47.95, 30/29.97, 24/23.98) as separate modes,
        // HDMI ones especially. Rounding both to "60Hz" makes them look like duplicates, so
        // fractional rates keep two decimals, as in System Settings.
        let rounded = refreshRate.rounded()
        if abs(refreshRate - rounded) < 0.005 { return "\(Int(rounded))Hz" }
        return String(format: "%.2fHz", refreshRate)
    }

    // MARK: - Enumeration helpers

    /// Returns all desktop-usable display modes for the given display, sorted by logical width
    /// descending, including HiDPI and duplicate low-resolution modes.
    /// Enumerating every mode takes milliseconds: call it off the main thread.
    static func availableModes(for displayID: CGDirectDisplayID) -> [DisplayMode] {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }

        var seen = Set<Int32>()
        return rawModes.compactMap { mode -> DisplayMode? in
            guard seen.insert(mode.ioDisplayModeID).inserted,  // deduplicate
                  mode.isUsableForDesktopGUI() else { return nil }
            return DisplayMode(mode)
        }
        .sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.refreshRate != rhs.refreshRate { return lhs.refreshRate > rhs.refreshRate }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return false
        }
    }

    /// Returns the current active display mode. A single cheap WindowServer lookup.
    static func currentMode(for displayID: CGDirectDisplayID) -> DisplayMode? {
        CGDisplayCopyDisplayMode(displayID).map(DisplayMode.init)
    }
}
