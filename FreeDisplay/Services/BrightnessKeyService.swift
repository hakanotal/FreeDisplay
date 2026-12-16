import AppKit
import ApplicationServices
import CoreGraphics
import os

// MARK: - C Event Tap Callback

/// Global C callback for the CGEventTap. `userInfo` carries an Unmanaged<BrightnessKeyService>.
/// Runs on the tap's own thread (see `BrightnessKeyService.start`).
private func brightnessKeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let service = Unmanaged<BrightnessKeyService>.fromOpaque(userInfo).takeUnretainedValue()
    return service.handleEvent(type: type, event: event)
}

// MARK: - BrightnessKeyTarget

/// Which displays the keyboard's brightness keys control (Settings → Brightness keys).
enum BrightnessKeyTarget: String, CaseIterable, Sendable {
    /// The display under the pointer: external displays through FreeDisplay, the built-in
    /// panel through macOS.
    case pointer
    /// Always the built-in panel: macOS handles every key press.
    case builtin
    /// Every external display FreeDisplay controls, together.
    case externals
    /// The external displays through FreeDisplay and the built-in panel through macOS.
    case all

    var label: String {
        switch self {
        case .pointer: return L("İmlecin olduğu ekran", "Display under pointer")
        case .builtin: return L("Dahili ekran", "Built-in display")
        case .externals: return L("Harici ekranlar", "External displays")
        case .all: return L("Tüm ekranlar", "All displays")
        }
    }
}

// MARK: - BrightnessKeyService

/// Intercepts macOS brightness keys and routes them according to `BrightnessKeyTarget`. By
/// default they go to the display under the mouse cursor: on an external display FreeDisplay
/// controls, the key event is consumed and that display's brightness is adjusted via
/// BrightnessService. Otherwise (built-in panel, Sidecar, AirPlay, virtual displays) the event
/// passes through and macOS handles it.
///
/// The tap runs on a dedicated thread: it filters every media key in the session, so it must
/// never wait for a busy main thread (macOS would stall all media keys, then disable the tap).
@MainActor
final class BrightnessKeyService: ObservableObject, @unchecked Sendable {
    static let shared = BrightnessKeyService()
    private init() {}

    private nonisolated static let targetDefaultsKey = "fd.brightnessKeys.target"

    /// False while macOS hasn't granted the permission the tap needs (Accessibility; called
    /// Device Control and Data Access on macOS 27). Settings shows a hint then.
    @Published private(set) var isTapActive = false

    /// Which displays the keys control. Saved; read by the tap thread through `tapLock`.
    @Published var target: BrightnessKeyTarget = BrightnessKeyService.savedTarget() {
        didSet {
            UserDefaults.standard.set(target.rawValue, forKey: Self.targetDefaultsKey)
            let target = self.target
            tapLock.withLock { tapTarget = target }
        }
    }

    private nonisolated static func savedTarget() -> BrightnessKeyTarget {
        UserDefaults.standard.string(forKey: targetDefaultsKey).flatMap(BrightnessKeyTarget.init(rawValue:)) ?? .pointer
    }

    // MARK: - NX Media Key Constants

    /// CGEventType raw value for NSSystemDefined / NX_SYSDEFINED events (media keys).
    private nonisolated static let systemDefinedEventType: UInt32 = 14
    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS — the subtype value for media/function keys.
    private nonisolated static let auxControlButtonsSubtype: Int16 = 8
    private nonisolated static let brightnessUpKey = 2    // NX_KEYTYPE_BRIGHTNESS_UP
    private nonisolated static let brightnessDownKey = 3  // NX_KEYTYPE_BRIGHTNESS_DOWN

    /// Each key press moves brightness by 1/16 (≈ 6.25 %), matching macOS native behaviour.
    private static let brightnessStep: Double = 100.0 / 16.0

    // MARK: - State shared with the tap thread (guarded by `tapLock`)

    private nonisolated let tapLock = NSLock()
    private nonisolated(unsafe) var managedDisplayIDs: Set<CGDirectDisplayID> = []
    private nonisolated(unsafe) var hasBuiltinDisplay: Bool = true
    private nonisolated(unsafe) var tapTarget: BrightnessKeyTarget = BrightnessKeyService.savedTarget()
    private nonisolated(unsafe) var tapPort: CFMachPort?
    private nonisolated(unsafe) var tapRunLoop: CFRunLoop?

    // MARK: - Main-actor state

    private var tapThread: Thread?
    private var accessibilityObserver: NSObjectProtocol?
    private var retryTimer: Timer?

    // MARK: - Start / Stop

    /// Installs the event tap. Requires Accessibility permission; without it, retries when the
    /// permission changes (and every 10 s as a fallback) instead of giving up.
    /// Safe to call multiple times — a running tap will not be re-created.
    func start() {
        guard tapThread == nil else { return }

        let retained = Unmanaged.passRetained(self)
        // Try creating the tap directly — AXIsProcessTrusted can be unreliable
        // with ad-hoc signed Debug builds (TCC entry invalidates after each rebuild).
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            // Media keys only. Keyboards that send brightness as ordinary key presses (codes
            // 144/145, many third-party ones) are deliberately left to macOS: handling them would
            // mean seeing every key press.
            eventsOfInterest: CGEventMask(1 << Self.systemDefinedEventType),
            callback: brightnessKeyEventCallback,
            userInfo: retained.toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            retained.release()
            if accessibilityObserver == nil {
                Self.log.error("Brightness-key event tap refused (no Accessibility / Device Control permission)")
            }
            waitForAccessibility()
            requestPermissionsOncePerVersion()
            return
        }

        stopWaitingForAccessibility()
        tapLock.withLock { tapPort = tap }

        // The tap thread owns `retained` and releases it only after `CFRunLoopRun()` returns
        // and the mach port is invalidated, preventing any use-after-free in the C callback.
        let box = TapThreadContext(tap: tap, source: source, retained: retained)
        let thread = Thread { [weak self] in
            defer {
                CFMachPortInvalidate(box.tap)
                box.retained.release()
            }
            guard let self, let runLoop = CFRunLoopGetCurrent() else { return }
            let shouldRun = self.tapLock.withLock { () -> Bool in
                guard self.tapPort === box.tap else { return false }
                self.tapRunLoop = runLoop
                return true
            }
            guard shouldRun else { return }
            CFRunLoopAddSource(runLoop, box.source, .commonModes)
            CGEvent.tapEnable(tap: box.tap, enable: true)
            CFRunLoopRun()  // until stop() stops this run loop
            CFRunLoopRemoveSource(runLoop, box.source, .commonModes)
            self.tapLock.withLock {
                if self.tapRunLoop === runLoop { self.tapRunLoop = nil }
            }
        }
        thread.name = "com.freedisplay.brightness-keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        tapThread = thread
        isTapActive = true
        Self.log.info("Brightness-key event tap installed")
#if DEBUG
        print("[BrightnessKeyService] Event tap installed")
#endif
    }

    /// Removes the event tap; the tap thread releases its retained reference once it exits.
    func stop() {
        stopWaitingForAccessibility()
        let (tap, runLoop) = tapLock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { tapPort = nil; tapRunLoop = nil }
            return (tapPort, tapRunLoop)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tapThread = nil
        isTapActive = false
    }

    /// Recreates the event tap after system wake (event taps can return from sleep inert).
    func restartAfterWake() {
        guard tapThread != nil else { return }
        stop()
        start()
    }

    /// The external displays whose brightness keys FreeDisplay handles. Set by DisplayManager.
    func updateManagedDisplays(_ displayIDs: Set<CGDirectDisplayID>, hasBuiltin: Bool = true) {
        tapLock.withLock {
            managedDisplayIDs = displayIDs
            hasBuiltinDisplay = hasBuiltin
        }
    }

    // MARK: - Accessibility

    /// Where the permission is in System Settings (the Accessibility list was renamed in
    /// macOS 27).
    static var permissionSettingsPath: String {
        if ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)) {
            return L("Gizlilik ve Güvenlik → Aygıt Denetimi ve Veri Erişimi",
                     "Privacy & Security → Device Control and Data Access")
        }
        return L("Gizlilik ve Güvenlik → Erişilebilirlik", "Privacy & Security → Accessibility")
    }

    /// The "Open" button next to the permission hint: asks macOS for both permissions and opens
    /// the System Settings page. The tap starts as soon as they are granted.
    ///
    /// Records left by an earlier build with another signature (every ad-hoc build, i.e. all
    /// versions before 2.4) make macOS deny the tap without asking, and turning FreeDisplay on in
    /// the list only updates the Accessibility record, not these two. So when the tap still
    /// can't start, FreeDisplay's own PostEvent and ListenEvent records are cleared first, and
    /// macOS asks again.
    func openPermissionSettings() {
        start(promptIfNeeded: false)
        guard tapThread == nil else { return }
        requestPermissions(resetStaleRecords: AXIsProcessTrusted())
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let permissionRequestBuildKey = "fd.brightnessKeys.permissionRequestBuild"
    private nonisolated static let log = Logger(subsystem: "com.freedisplay.app", category: "keys")

    /// Internal start helper so `openPermissionSettings` can probe without double-prompting.
    private func start(promptIfNeeded: Bool) {
        if promptIfNeeded {
            start()
        } else {
            guard tapThread == nil else { return }
            let savedBuild = UserDefaults.standard.string(forKey: Self.permissionRequestBuildKey)
            let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            UserDefaults.standard.set(currentBuild, forKey: Self.permissionRequestBuildKey)
            start()
            if let savedBuild {
                UserDefaults.standard.set(savedBuild, forKey: Self.permissionRequestBuildKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.permissionRequestBuildKey)
            }
        }
    }

    /// The first time a build can't start the tap, ask right away instead of waiting for the
    /// Settings button. Only resets stale TCC records when `AXIsProcessTrusted()` is already true
    /// yet `CGEvent.tapCreate` still failed (outdated code requirement from an ad-hoc build), so a
    /// transient failure at login never wipes a valid certificate-pinned Accessibility grant.
    private func requestPermissionsOncePerVersion() {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        guard UserDefaults.standard.string(forKey: Self.permissionRequestBuildKey) != build else { return }
        UserDefaults.standard.set(build, forKey: Self.permissionRequestBuildKey)
        requestPermissions(resetStaleRecords: AXIsProcessTrusted())
    }

    private func requestPermissions(resetStaleRecords: Bool) {
        if resetStaleRecords {
            Task.detached(priority: .userInitiated) {
                for service in ["Accessibility", "PostEvent", "ListenEvent"] {
                    Self.resetPermissionRecord(service)
                }
                await MainActor.run {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    _ = CGRequestListenEventAccess()
                }
            }
        } else {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            _ = CGRequestListenEventAccess()
        }
    }

    /// `tccutil reset <service> <this app's bundle ID>`: only FreeDisplay's own record.
    private nonisolated static func resetPermissionRecord(_ service: String) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
#if DEBUG
            print("[BrightnessKeyService] tccutil reset \(service) failed: \(error)")
#endif
        }
    }

    private func waitForAccessibility() {
        if accessibilityObserver == nil {
            // Posted when any app's Accessibility permission changes. TCC updates its database
            // a moment later, so try again after a short delay.
            accessibilityObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
            ) { _ in
                Task { @MainActor in
                    for delay: UInt64 in [500_000_000, 2_000_000_000] {
                        try? await Task.sleep(nanoseconds: delay)
                        BrightnessKeyService.shared.start()
                        if BrightnessKeyService.shared.tapThread != nil { return }
                    }
                }
            }
        }
        if retryTimer == nil {
            let timer = Timer(timeInterval: 10, repeats: true) { _ in
                MainActor.assumeIsolated { BrightnessKeyService.shared.start() }
            }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            retryTimer = timer
        }
    }

    private func stopWaitingForAccessibility() {
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
        accessibilityObserver = nil
        retryTimer?.invalidate()
        retryTimer = nil
    }

    // MARK: - Event Handling (tap thread)

    /// Returns the event to pass it through, or nil to consume it.
    nonisolated func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passThrough = Unmanaged.passUnretained(event)

        // Re-enable the tap if the system disabled it due to a timeout. Leave explicit user/Secure Input disables alone.
        if type == .tapDisabledByTimeout {
            if let tap = tapLock.withLock({ tapPort }) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return passThrough
        }
        if type == .tapDisabledByUserInput {
            return passThrough
        }

        guard type.rawValue == Self.systemDefinedEventType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype else { return passThrough }

        // Let modifier shortcuts (e.g. Option+Brightness to open System Settings → Displays) pass through.
        let blockedModifiers: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl]
        guard event.flags.intersection(blockedModifiers).isEmpty else { return passThrough }

        let data1 = nsEvent.data1
        let keyCode = (data1 >> 16) & 0xFF
        let isKeyDown = ((data1 >> 8) & 0xFF) == 0x0A
        guard keyCode == Self.brightnessUpKey || keyCode == Self.brightnessDownKey,
              isKeyDown else { return passThrough }

        let (target, managed, hasBuiltin) = tapLock.withLock { (tapTarget, managedDisplayIDs, hasBuiltinDisplay) }
        guard target != .builtin, !managed.isEmpty else { return passThrough }

        // The display under the pointer (global CG coordinates). A fresh event carries the
        // current pointer location.
        let location = CGEvent(source: nil)?.location ?? event.location
        var pointerDisplay: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(location, 1, &pointerDisplay, &count) != .success || count == 0 {
            pointerDisplay = kCGNullDirectDisplay
        }

        let displays: [CGDirectDisplayID]
        switch target {
        case .builtin:
            return passThrough
        case .pointer:
            guard managed.contains(pointerDisplay) else { return passThrough }
            displays = [pointerDisplay]
        case .externals, .all:
            displays = managed.sorted()
        }

        let up = keyCode == Self.brightnessUpKey
        let hudDisplay = displays.contains(pointerDisplay) ? pointerDisplay : displays[0]
        // In "all" mode with an active built-in display, macOS adjusts the built-in panel (and
        // shows its own indicator there). Without a built-in display (clamshell / desktop Mac),
        // consume the event so macOS doesn't double-step an Apple external display.
        let passToBuiltin = target == .all && hasBuiltin
        let showsHUD = !passToBuiltin || displays.contains(pointerDisplay)
        Task { @MainActor in
            BrightnessKeyService.shared.adjustBrightness(of: displays, up: up,
                                                         hudDisplay: showsHUD ? hudDisplay : nil)
        }
        return passToBuiltin ? passThrough : nil
    }

    private func adjustBrightness(of displayIDs: [CGDirectDisplayID], up: Bool, hudDisplay: CGDirectDisplayID?) {
        let displays = DisplayManagerAccessor.shared.displays
        for displayID in displayIDs {
            guard let display = displays.first(where: { $0.displayID == displayID }) else {
                Self.log.error("Brightness key for unknown display \(displayID)")
                continue
            }
            // Step from where an animation is heading, so fast presses and key repeat add up.
            let base = BrightnessService.shared.targetBrightness(for: display)
            let newBrightness = max(0.0, min(100.0, base + (up ? Self.brightnessStep : -Self.brightnessStep)))
            Self.log.info("Brightness key → display \(displayID) (\(String(describing: display.brightnessControl), privacy: .public)): \(Int(base)) → \(Int(newBrightness))")
            BrightnessService.shared.setBrightnessSmooth(newBrightness, for: display)
            if displayID == hudDisplay, let screen = NSScreen.screen(for: displayID) {
                BrightnessHUDService.shared.show(brightness: newBrightness, on: screen)
            }
        }
    }
}

/// Hands the tap, its run-loop source, and the callback's retained self reference to the tap thread.
private final class TapThreadContext: @unchecked Sendable {
    let tap: CFMachPort
    let source: CFRunLoopSource
    let retained: Unmanaged<BrightnessKeyService>

    init(tap: CFMachPort, source: CFRunLoopSource, retained: Unmanaged<BrightnessKeyService>) {
        self.tap = tap
        self.source = source
        self.retained = retained
    }
}
