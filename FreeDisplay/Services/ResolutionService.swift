import Foundation
@preconcurrency import CoreGraphics

/// Service responsible for reading and changing display resolution modes.
@MainActor
final class ResolutionService: @unchecked Sendable {
    static let shared = ResolutionService()
    private init() {}

    // MARK: - Sleep / wake

    /// Active mode per display UUID, captured right before sleep. Matched back by its timing,
    /// not its ID: a monitor behind an adapter can come back with a renumbered mode list.
    private var modesBeforeSleep: [String: DisplayMode] = [:]

    private static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    func snapshotModesBeforeSleep() {
        var snapshot: [String: DisplayMode] = [:]
        for displayID in Self.onlineDisplayIDs() {
            if let mode = DisplayMode.currentMode(for: displayID) {
                snapshot[DisplayInfo.uuidString(for: displayID)] = mode
            }
        }
        modesBeforeSleep = snapshot
    }

    /// Puts back any mode that changed while the displays slept. Runs sequentially so display
    /// configuration transactions never collide on multi-monitor setups, skips mirror targets,
    /// and uses the same CGS fallback as manual mode switches.
    func restoreModesAfterWake() {
        let snapshot = modesBeforeSleep
        modesBeforeSleep = [:]
        let pending: [(CGDirectDisplayID, DisplayMode)] = Self.onlineDisplayIDs().compactMap { displayID in
            guard CGDisplayMirrorsDisplay(displayID) == kCGNullDirectDisplay,
                  let saved = snapshot[DisplayInfo.uuidString(for: displayID)],
                  let current = DisplayMode.currentMode(for: displayID),
                  !current.hasSameTiming(as: saved) else { return nil }
            return (displayID, saved)
        }
        guard !pending.isEmpty else { return }

        Task.detached(priority: .userInitiated) {
            for (displayID, saved) in pending {
                guard let cgMode = ResolutionService.mode(withTiming: saved, on: displayID) else { continue }
                var ok = await ResolutionService.applyModeSync(cgMode, on: displayID)
                if !ok {
                    let target = DisplayMode(cgMode)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if ResolutionService.isActive(target, on: displayID) {
                        ok = true
                    } else {
                        ok = await ResolutionService.cgsFallback(target: target, on: displayID)
                    }
                }
                #if DEBUG
                print("[ResolutionService] wake restore \(saved.resolutionString)@\(saved.refreshRate) on displayID=\(displayID) success=\(ok)")
                #endif
            }
        }
    }

    /// The display's mode with `target`'s timing: the same ID when it still names this timing
    /// (HDMI sinks can list one timing twice, e.g. at another color depth), else any mode with
    /// the same timing. Enumerates every mode: call it off the main thread.
    nonisolated static func mode(withTiming target: DisplayMode, on displayID: CGDirectDisplayID) -> CGDisplayMode? {
        let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else { return nil }
        return rawModes.first(where: { $0.ioDisplayModeID == target.id && DisplayMode($0).hasSameTiming(as: target) })
            ?? rawModes.first(where: { DisplayMode($0).hasSameTiming(as: target) })
    }

    /// Whether the display's active mode has `target`'s timing (whatever its ID now is).
    nonisolated static func isActive(_ target: DisplayMode, on displayID: CGDirectDisplayID) -> Bool {
        DisplayMode.currentMode(for: displayID)?.hasSameTiming(as: target) == true
    }

    // MARK: - Apply

    /// Sets a display mode on `displayID`. `mode` must come from this display's own mode list:
    /// mode IDs are per display. Mirror targets are refused (their mode follows the mirror
    /// source; change the resolution there).
    func setDisplayMode(_ mode: DisplayMode, for displayID: CGDirectDisplayID) async -> Bool {
        guard CGDisplayMirrorsDisplay(displayID) == kCGNullDirectDisplay else { return false }

        // Enumerate modes off the main thread to avoid blocking the UI.
        let cgMode: CGDisplayMode? = await Task.detached(priority: .userInitiated) {
            let options: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
            guard let allRaw = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else { return nil }
            return allRaw.first(where: {
                $0.ioDisplayModeID == mode.ioDisplayModeID && DisplayMode($0).hasSameTiming(as: mode)
            }) ?? ResolutionService.bestMatchingMode(in: allRaw, for: mode)
        }.value

        guard let cgMode else {
#if DEBUG
            print("[ResolutionService] No matching CGDisplayMode for \(mode.width)×\(mode.height) hiDPI=\(mode.isHiDPI) on displayID=\(displayID)")
#endif
            return false
        }

        if await ResolutionService.applyModeSync(cgMode, on: displayID) {
            return true
        }
        // Behind an adapter the link retrains on every mode change, and the transaction can
        // report failure although the mode was applied. Forcing it again blanks the screen
        // once more. Compared by timing: the retrained list can have renumbered the mode.
        let target = DisplayMode(cgMode)
        try? await Task.sleep(nanoseconds: 300_000_000)
        if Self.isActive(target, on: displayID) {
            return true
        }
#if DEBUG
        print("[ResolutionService] Standard API failed, trying CGS fallback for \(target.resolutionString)@\(target.refreshRate)")
#endif
        return await Self.cgsFallback(target: target, on: displayID)
    }

    // MARK: - Mode attribute matching

    /// Finds the mode in `rawModes` with `mode`'s logical size, preferring the same HiDPI flag
    /// and then the closest refresh rate. Used when the mode ID is gone (the list was
    /// re-enumerated, e.g. an adapter retrained the link), so a 120 Hz pick doesn't silently
    /// become whichever same-size mode happens to come first.
    nonisolated static func bestMatchingMode(in rawModes: [CGDisplayMode], for mode: DisplayMode) -> CGDisplayMode? {
        let sameSize = rawModes.filter {
            $0.width == mode.width && $0.height == mode.height && $0.isUsableForDesktopGUI()
        }
        let sameKind = sameSize.filter { ($0.pixelWidth > $0.width) == mode.isHiDPI }
        return (sameKind.isEmpty ? sameSize : sameKind).min {
            abs($0.refreshRate - mode.refreshRate) < abs($1.refreshRate - mode.refreshRate)
        }
    }

    // MARK: - Commit via public CG API (async, call off main thread)

    /// Applies a display mode change off the calling thread.
    /// The entire Begin→Configure→Complete transaction runs inside `CGHelpers.runWithTimeout`
    /// so `CGCompleteDisplayConfiguration` cannot block indefinitely on WindowServer IPC.
    nonisolated static func applyModeSync(_ cgMode: CGDisplayMode, on displayID: CGDirectDisplayID) async -> Bool {
        await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success,
                  let cfg = config else {
                #if DEBUG
                print("[ResolutionService] CGBeginDisplayConfiguration failed")
                #endif
                return false
            }

            let result = CGConfigureDisplayWithDisplayMode(cfg, displayID, cgMode, nil)
            guard result == .success else {
                CGCancelDisplayConfiguration(cfg)
                #if DEBUG
                print("[ResolutionService] CGConfigureDisplayWithDisplayMode failed (\(result.rawValue)) displayID=\(displayID) modeID=\(cgMode.ioDisplayModeID)")
                #endif
                return false
            }

            // .permanently, like System Settings: WindowServer then restores this mode itself
            // after reconnect, wake and restart (.forSession changes get reverted).
            let complete = CGCompleteDisplayConfiguration(cfg, .permanently)
            #if DEBUG
            if complete != .success {
                print("[ResolutionService] CGCompleteDisplayConfiguration failed (\(complete.rawValue))")
            }
            #endif
            return complete == .success
        }
    }

    // MARK: - CGSConfigureDisplayMode fallback (private API)

    /// Applies `target` by its raw mode number using the CGS private API.
    /// CGSConfigureDisplayMode(config, displayID, modeNum) bypasses some of the
    /// restrictions that CGConfigureDisplayWithDisplayMode has on certain display configs.
    /// It must run inside a CGBeginDisplayConfiguration transaction. The mode number is
    /// resolved again by timing first: the failed attempt can have retrained the link and
    /// renumbered the list, and a stale number may name another mode. Completing the
    /// transaction can succeed without the mode actually changing, so success is verified
    /// by reading the active mode's timing back.
    private nonisolated static func cgsFallback(target: DisplayMode, on displayID: CGDirectDisplayID) async -> Bool {
        let completed = await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            guard let modeID = mode(withTiming: target, on: displayID)?.ioDisplayModeID else { return false }
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return false }
            guard CGSConfigureDisplayMode(cfg, displayID, modeID) == .success else {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            // On return the configuration is no longer valid, whether or not it succeeded.
            // Its result isn't reliable here; the read-back below decides.
            _ = CGCompleteDisplayConfiguration(cfg, .permanently)
            return true
        }
        guard completed else { return false }

        // Wait for the mode change to propagate before reading back.
        try? await Task.sleep(nanoseconds: 100_000_000)
        let success = isActive(target, on: displayID)
#if DEBUG
        print("[ResolutionService] CGS fallback: success=\(success) \(target.resolutionString)@\(target.refreshRate) displayID=\(displayID)")
#endif
        return success
    }
}
