import Foundation
import os
import ServiceManagement

/// Manages "Launch at Login" via Apple's native `SMAppService.mainApp` API.
///
/// Using `SMAppService.mainApp` instead of a legacy `~/Library/LaunchAgents` plist avoids
/// macOS Background Task Management (BTM) / LWCR desyncs and infinite `KeepAlive` restart loops
/// when the app is updated or moved, reflects System Settings toggles accurately, and shows
/// FreeDisplay under its own app identity rather than "Unknown Developer".
@MainActor
final class LaunchService: @unchecked Sendable {
    static let shared = LaunchService()
    private init() {}

    static let legacyAgentLabel = "com.freedisplay.app.agent"
    /// Passed by legacy launchd agents from <= v2.4 so a final migrated launch is recognized.
    static let managedLaunchArgument = "--launchd"

    /// True when a legacy launchd agent started this process (before migration removes it).
    static var isManagedLaunch: Bool {
        CommandLine.arguments.contains(managedLaunchArgument)
    }

    private static let log = Logger(subsystem: "com.freedisplay.app", category: "launch")

    private var legacyAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.legacyAgentLabel).plist")
    }

    private var domain: String { "gui/\(getuid())" }
    private var legacyJob: String { "\(domain)/\(Self.legacyAgentLabel)" }

    // MARK: - State

    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    // MARK: - Enable / Disable

    @discardableResult
    func enable() -> Bool {
        removeLegacyAgentIfPresent()
        do {
            try SMAppService.mainApp.register()
            return isEnabled
        } catch {
            Self.log.error("Enabling launch at login failed: \(error.localizedDescription, privacy: .public)")
            return isEnabled
        }
    }

    @discardableResult
    func disable() -> Bool {
        removeLegacyAgentIfPresent()
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            Self.log.error("Disabling launch at login failed: \(error.localizedDescription, privacy: .public)")
        }
        return !isEnabled
    }

    /// Toggle and return the new state.
    @discardableResult
    func toggle() -> Bool {
        if isEnabled {
            disable()
            return false
        } else {
            return enable()
        }
    }

    // MARK: - Launch-time Sync

    /// Called once at launch: migrates any legacy `~/Library/LaunchAgents` plist from earlier
    /// versions to `SMAppService.mainApp`, and removes the broken legacy agent so launchd never
    /// retries it on BTM/LWCR mismatches.
    func prepareAtLaunch() {
        let hadLegacyAgent = FileManager.default.fileExists(atPath: legacyAgentURL.path)
        guard hadLegacyAgent else { return }
        Self.log.notice("Migrating legacy launchd agent to SMAppService.mainApp")
        removeLegacyAgentIfPresent()
        if SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
            } catch {
                Self.log.error("SMAppService migration register failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Legacy Cleanup

    private func removeLegacyAgentIfPresent() {
        let plistExists = FileManager.default.fileExists(atPath: legacyAgentURL.path)
        guard plistExists || Self.isManagedLaunch else { return }
        launchctl("disable", legacyJob)
        // Booting out the job while running inside it would kill this process immediately;
        // removing the plist and disabling the job ensures it is gone after exit/logout.
        if !Self.isManagedLaunch {
            launchctl("bootout", legacyJob)
        }
        if plistExists {
            try? FileManager.default.removeItem(at: legacyAgentURL)
        }
    }

    @discardableResult
    private func launchctl(_ arguments: String...) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
