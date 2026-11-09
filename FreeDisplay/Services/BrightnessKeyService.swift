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
    private nonisolated(unsafe) var tapTarget: BrightnessKeyTarget = BrightnessKeyService.savedTarget()
    private nonisolated(unsafe) var tapPort: CFMachPort?
    private nonisolated(unsafe) var tapRunLoop: CFRunLoop?

    // MARK: - Main-actor state

    private var tapThread: Thread?
    /// Retained reference passed into the C callback. Released in stop().
    private var selfRetained: Unmanaged<BrightnessKeyService>?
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

        selfRetained = retained
        stopWaitingForAccessibility()
        tapLock.withLock { tapPort = tap }

        let box = TapThreadContext(tap: tap, source: source)
        let thread = Thread { [weak self] in
            guard let runLoop = CFRunLoopGetCurrent() else { return }
            self?.tapLock.withLock { self?.tapRunLoop = runLoop }
            CFRunLoopAddSource(runLoop, box.source, .commonModes)
            CGEvent.tapEnable(tap: box.tap, enable: true)
            CFRunLoopRun()  // until stop() stops this run loop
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

    /// Removes the event tap and releases the retained self reference.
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
        selfRetained?.release()
        selfRetained = nil
    }

    /// The external displays whose brightness keys FreeDisplay handles. Set by DisplayManager.
    func updateManagedDisplays(_ displayIDs: Set<CGDirectDisplayID>) {
        tapLock.withLock { managedDisplayIDs = displayIDs }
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
        start()
        guard tapThread == nil else { return }
        requestPermissions()
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        start()
    }

    private static let permissionRequestBuildKey = "fd.brightnessKeys.permissionRequestBuild"
    private nonisolated static let log = Logger(subsystem: "com.freedisplay.app", category: "keys")

    /// The first time a build can't start the tap, ask right away instead of waiting for the
    /// Settings button: without its own request macOS only denies the tap silently (an
    /// undecided or outdated record never shows a prompt by itself). Once per build, so a user
    /// who declined isn't asked at every launch.
    private func requestPermissionsOncePerVersion() {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        guard UserDefaults.standard.string(forKey: Self.permissionRequestBuildKey) != build else { return }
        UserDefaults.standard.set(build, forKey: Self.permissionRequestBuildKey)
        requestPermissions()
    }

    /// Clears FreeDisplay's own permission records and asks again. The active event tap rests on
    /// the Accessibility grant (Device Control and Data Access on macOS 27); macOS derives the
    /// PostEvent and ListenEvent checks from it ("service policy") and won't prompt for those
    /// directly. Records an earlier build with another signature left behind (every ad-hoc
    /// build, i.e. all versions before 2.4) keep failing even after the user flips the switch,
    /// so they are removed, and the Accessibility request shows the system prompt with its
    /// "Open System Settings" button and a fresh entry in the list.
    private func requestPermissions() {
        for service in ["Accessibility", "PostEvent", "ListenEvent"] {
            Self.resetPermissionRecord(service)
        }
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        _ = CGRequestListenEventAccess()
    }

    /// `tccutil reset <service> <this app's bundle ID>`: only FreeDisplay's own record.
    private static func resetPermissionRecord(_ service: String) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleID]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()  // returns at once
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

        // Re-enable the tap if the system disabled it (e.g. after a timeout).
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = tapLock.withLock({ tapPort }) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return passThrough
        }

        guard type.rawValue == Self.systemDefinedEventType,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtonsSubtype else { return passThrough }

        let data1 = nsEvent.data1
        let keyCode = (data1 >> 16) & 0xFF
        let isKeyDown = (data1 & 0x0100) == 0   // bit 8 clear → key down
        guard keyCode == Self.brightnessUpKey || keyCode == Self.brightnessDownKey,
              isKeyDown else { return passThrough }

        let (target, managed) = tapLock.withLock { (tapTarget, managedDisplayIDs) }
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
        // In "all" mode macOS adjusts the built-in panel (and shows its own indicator there):
        // only show ours when the pointer is on one of the external displays.
        let showsHUD = target != .all || displays.contains(pointerDisplay)
        Task { @MainActor in
            BrightnessKeyService.shared.adjustBrightness(of: displays, up: up,
                                                         hudDisplay: showsHUD ? hudDisplay : nil)
        }
        // Consume the event so macOS doesn't also adjust the built-in display, except in
        // "all" mode, where macOS adjusts the built-in display itself.
        return target == .all ? passThrough : nil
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

/// Hands the tap and its run-loop source to the tap thread.
private final class TapThreadContext: @unchecked Sendable {
    let tap: CFMachPort
    let source: CFRunLoopSource

    init(tap: CFMachPort, source: CFRunLoopSource) {
        self.tap = tap
        self.source = source
    }
}
