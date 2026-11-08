import Foundation
import CoreGraphics

struct DisplayPresetEntry: Codable, Identifiable {
    var id = UUID()
    var displayUUID: String       // matches physical display
    var width: Int
    var height: Int
    var isHiDPI: Bool
    /// Refresh rate when the preset was saved (Hz). Nil in presets saved by older versions:
    /// they apply the highest rate of the saved resolution, as before.
    var refreshRate: Double?
    var brightness: Double?       // optional brightness 0.0-1.0
    var arrangementX: Double?     // optional position
    var arrangementY: Double?
}

struct DisplayPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var icon: String              // SF Symbol name
    var displays: [DisplayPresetEntry]
}
