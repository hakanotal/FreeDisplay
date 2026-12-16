import SwiftUI

// MARK: - Shared Icon Helper

/// A colored rounded-square SF Symbol icon, consistent with macOS Settings style.
struct MenuItemIcon: View {
    let systemName: String
    var color: Color = .blue

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(color))
    }
}

// MARK: - Disclosure

/// How sections open and close (same as FreeAudio). The panel's height is not animated:
/// MenuBarExtra sizes its window to the content, and an animated height change resizes and
/// redraws the window frame by frame, which lags behind the content (rows sliding under a
/// window that already snapped). The panel snaps to its new size, new content fades in
/// quickly, closing is immediate, and only the chevron turns.
enum Disclosure {
    static let chevron: Animation = .easeOut(duration: 0.15)
    static var content: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12)), removal: .identity)
    }
}

// MARK: - ExpandableRow

struct ExpandableRow: View {
    let icon: String
    var iconColor: Color = .blue
    let label: String
    var subtitle: String? = nil
    @Binding var isExpanded: Bool
    @State private var isHovered = false

    var body: some View {
        HStack {
            MenuItemIcon(systemName: icon, color: iconColor)
            Text(label).font(.body)
            Spacer()
            if let sub = subtitle, !sub.isEmpty {
                Text(sub)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(Disclosure.chevron, value: isExpanded)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0))
        .contentShape(Rectangle())
        .onTapGesture { isExpanded.toggle() }
        .onHover { isHovered = $0 }
        .accessibilityLabel(isExpanded ? L("\(label), genişletildi", "\(label), expanded") : L("\(label), daraltıldı", "\(label), collapsed"))
        .accessibilityHint(L("Bu bölümü genişletmek veya daraltmak için tıklayın", "Click to expand or collapse this section"))
        .accessibilityAddTraits(.isButton)
        .help(L("Bu bölümü genişletmek veya daraltmak için tıklayın", "Click to expand or collapse this section"))
    }
}

struct MenuBarView: View {
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var updateService = UpdateService.shared
    @ObservedObject private var settings = SettingsService.shared
    @State private var expandedDisplayIDs: Set<CGDirectDisplayID> = []
    @State private var showArrangement: Bool = false
    @State private var showVirtualDisplays: Bool = false
    @State private var showAutoBrightness: Bool = false
    @State private var showNightMode: Bool = false
    @State private var showSettings: Bool = false
    @State private var quitHovered = false
    @State private var contentHeight: CGFloat = 0

    /// FreeDisplay's own virtual displays are managed in the Virtual Displays section.
    private var visibleDisplays: [DisplayInfo] {
        displayManager.displays.filter { !$0.isVirtual }
    }

    var body: some View {
        VStack(spacing: 0) {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // Display list
                ForEach(visibleDisplays) { display in
                    VStack(spacing: 0) {
                        DisplayRowView(
                            display: display,
                            isExpanded: expandedDisplayIDs.contains(display.displayID),
                            onToggleExpand: {
                                if expandedDisplayIDs.contains(display.displayID) {
                                    expandedDisplayIDs.remove(display.displayID)
                                } else {
                                    expandedDisplayIDs.insert(display.displayID)
                                }
                            }
                        )

                        if expandedDisplayIDs.contains(display.displayID) {
                            DisplayDetailView(display: display)
                                .transition(Disclosure.content)
                        }
                    }
                    // A display ID can be handed to another monitor; its rows must not keep the
                    // previous monitor's view state (slider values, toggles).
                    .id(display.displayUUID)
                }

                // Preset list
                Divider()
                    .opacity(0.3)
                    .padding(.vertical, 2)

                PresetListView()

                // Display arrangement section (matches ArrangementView: includes virtual displays,
                // excludes mirror targets which share their source's frame)
                if displayManager.displays.filter({ !$0.isMirrorTarget }).count > 1 {
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 2)

                    ExpandableRow(
                        icon: "rectangle.3.offgrid",
                        iconColor: .blue,
                        label: L("Ekranları Düzenle", "Arrange Displays"),
                        isExpanded: $showArrangement
                    )

                    if showArrangement {
                        ArrangementView()
                            .environmentObject(displayManager)
                            .transition(Disclosure.content)
                    }
                }

                Divider()
                    .opacity(0.3)
                    .padding(.vertical, 2)

                // Combined brightness control
                if settings.showCombinedBrightness {
                    CombinedBrightnessView(displays: visibleDisplays)
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 2)
                }

                // Tools section header
                Text(L("Araçlar", "Tools"))
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 2)

                // Virtual display tool entry
                ExpandableRow(
                    icon: "display.2",
                    iconColor: .blue,
                    label: L("Sanal Ekranlar", "Virtual Displays"),
                    isExpanded: $showVirtualDisplays
                )

                if showVirtualDisplays {
                    VirtualDisplayView()
                        .padding(.leading, 8)
                        .transition(Disclosure.content)
                }

                // Auto brightness entry
                ExpandableRow(
                    icon: "sun.and.horizon.fill",
                    iconColor: .orange,
                    label: L("Otomatik Parlaklık", "Auto Brightness"),
                    isExpanded: $showAutoBrightness
                )

                if showAutoBrightness {
                    AutoBrightnessView()
                        .padding(.leading, 8)
                        .transition(Disclosure.content)
                }

                // Night mode (blue light filter)
                NightModeHeader(isExpanded: $showNightMode)

                if showNightMode {
                    NightModeView()
                        .padding(.leading, 8)
                        .transition(Disclosure.content)
                }

                Divider()
                    .opacity(0.3)
                    .padding(.vertical, 2)

                // Settings section
                ExpandableRow(
                    icon: "gearshape.fill",
                    iconColor: .gray,
                    label: L("Ayarlar", "Settings"),
                    isExpanded: $showSettings
                )

                if showSettings {
                    SettingsView()
                        .padding(.leading, 8)
                        .transition(Disclosure.content)
                }

                Divider()
                    .opacity(0.3)
                    .padding(.vertical, 2)

                // Update notice
                if updateService.hasUpdate, let ver = updateService.latestVersion {
                    UpdateBanner(version: ver)
                }

            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        // macOS 27 sizes the MenuBarExtra window to the content's minimum size, and a bare
        // ScrollView's minimum height is 0 (only the footer would show). Pin the ScrollView
        // to the measured content height, capped so long content still scrolls.
        .frame(height: min(contentHeight, 640))
        .animation(nil, value: contentHeight)

        Divider().opacity(0.3)

        // Version and Quit (pinned to the bottom, does not scroll with content)
        HStack {
            Text("FreeDisplay v\(updateService.currentVersion)")
                .font(.caption)
                .fontWeight(.medium)
                .foregroundColor(.secondary)
            Spacer()
            Button(action: {
                NSApplication.shared.terminate(nil)
            }) {
                HStack(spacing: 3) {
                    Image(systemName: "xmark")
                        .accessibilityHidden(true)
                    Text(L("Çıkış", "Quit"))
                }
                .font(.body)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(quitHovered ? Color.primary.opacity(0.06) : .clear)
                .cornerRadius(6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(quitHovered ? .red : .secondary)
            .onHover { quitHovered = $0 }
            .help(L("FreeDisplay'den çık", "Quit FreeDisplay"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)

        } // end VStack
        // No flexible maxHeight frame here: it let the panel stay taller than its content
        // (content centered with gaps). Height is capped by the ScrollView frame above.
        .frame(width: 340)
        .padding(.vertical, 8)
        .topResizeAnchor()
        .onReceive(displayManager.$displays) { newDisplays in
            let validIDs = Set(newDisplays.map { $0.displayID })
            expandedDisplayIDs = expandedDisplayIDs.intersection(validIDs)
        }
        .task {
            if settings.checkUpdatesOnLaunch {
                await updateService.checkForUpdates()
            }
        }
    }
}

private extension View {
    /// Keeps the panel pinned under the menu bar while it grows/shrinks (macOS 26+).
    @ViewBuilder func topResizeAnchor() -> some View {
        if #available(macOS 26.0, *) {
            windowResizeAnchor(.top)
        } else {
            self
        }
    }
}

/// "New version available" with "Update" (download, install, restart) when the app can replace
/// itself, and a link to the release notes.
private struct UpdateBanner: View {
    @ObservedObject private var updates = UpdateService.shared
    let version: String

    private var isBusy: Bool {
        updates.installState == .downloading || updates.installState == .installing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundColor(.green)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(statusText)
                    .font(.caption)
                    .foregroundColor(.green)
                Spacer(minLength: 4)
                if isBusy {
                    ProgressView()
                        .scaleEffect(0.5)
                        .frame(width: 16, height: 16)
                } else {
                    Button(L("Görüntüle", "View")) { updates.openReleasePage() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundColor(.blue)
                        .help(L("Sürüm notlarını aç", "Open the release notes"))
                    if updates.canInstall {
                        Button(L("Güncelle", "Update")) { Task { await updates.installUpdate() } }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                            .help(L("İndir, kur ve FreeDisplay'i yeniden başlat", "Download, install and restart FreeDisplay"))
                    }
                }
            }
            if case .failed(let message) = updates.installState {
                Text(message)
                    .font(.caption2)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.green.opacity(0.08))
        .cornerRadius(6)
        .padding(.horizontal, 8)
    }

    private var statusText: String {
        switch updates.installState {
        case .downloading: return L("v\(version) indiriliyor…", "Downloading v\(version)…")
        case .installing: return L("v\(version) kuruluyor…", "Installing v\(version)…")
        case .idle, .failed: return L("Yeni sürüm v\(version) mevcut", "New version v\(version) available")
        }
    }
}

/// The Night Mode section header. Observes NightModeService itself, so dragging the warmth
/// slider doesn't re-render the whole panel on every tick.
private struct NightModeHeader: View {
    @ObservedObject private var nightMode = NightModeService.shared
    @Binding var isExpanded: Bool

    var body: some View {
        ExpandableRow(
            icon: "moon.fill",
            iconColor: nightMode.isActive ? .indigo : .gray,
            label: L("Gece Modu", "Night Mode"),
            subtitle: NightModeView.subtitle(for: nightMode),
            isExpanded: $isExpanded
        )
    }
}

// MARK: - SettingsView (embedded in MenuBarView)

struct SettingsView: View {
    @ObservedObject private var settings = SettingsService.shared
    @ObservedObject private var keys = BrightnessKeyService.shared
    @EnvironmentObject var displayManager: DisplayManager

    /// A display the brightness keys can be routed to (the same set BrightnessKeyService manages).
    private var hasExternalDisplay: Bool {
        displayManager.displays.contains { !$0.isBuiltin && !$0.isVirtual }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Dil / Language
            HStack(spacing: 6) {
                MenuItemIcon(systemName: "globe", color: .indigo)
                    .accessibilityHidden(true)
                Text(L("Dil", "Language"))
                    .font(.body)
                Spacer(minLength: 8)
                Picker("", selection: Binding(
                    get: { LanguageStore.shared.language },
                    set: { newValue in
                        LanguageStore.shared.language = newValue
                        displayManager.relocalizeDisplayNames()
                    }
                )) {
                    Text(verbatim: "Türkçe").tag(AppLanguage.tr)
                    Text(verbatim: "English").tag(AppLanguage.en)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .help(L("Arayüz dili", "Interface language"))

            // Brightness keys
            HStack(spacing: 6) {
                MenuItemIcon(systemName: "keyboard", color: .orange)
                    .accessibilityHidden(true)
                Text(L("Parlaklık tuşları", "Brightness keys"))
                    .font(.body)
                Spacer(minLength: 8)
                Picker("", selection: $keys.target) {
                    ForEach(BrightnessKeyTarget.allCases, id: \.self) { target in
                        Text(target.label).tag(target)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                // Without an external display every choice means the same thing (macOS
                // handles the keys). The choice is kept for when one is connected.
                .disabled(!hasExternalDisplay)
            }
            .padding(.horizontal, 12)
            .help(L("Klavyenin parlaklık tuşlarının hangi ekranları ayarlayacağı",
                    "Which displays the keyboard's brightness keys adjust"))

            if !hasExternalDisplay {
                Text(L("Harici ekran bağlı değil: tuşlar dahili ekranı ayarlar",
                       "No external display connected: the keys adjust the built-in display"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 38)
                    .padding(.trailing, 12)
            }

            if !keys.isTapActive {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(L("Tuşlar için izin gerekli: \(BrightnessKeyService.permissionSettingsPath)",
                           "The keys need permission: \(BrightnessKeyService.permissionSettingsPath)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(L("Aç", "Open")) { keys.openPermissionSettings() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }

            // Launch at login
            Toggle(isOn: Binding(
                get: { settings.launchAtLogin },
                set: { newValue in
                    if newValue {
                        LaunchService.shared.enable()
                    } else {
                        LaunchService.shared.disable()
                    }
                    settings.launchAtLogin = LaunchService.shared.isEnabled
                }
            )) {
                HStack(spacing: 6) {
                    MenuItemIcon(systemName: "power", color: .green)
                        .accessibilityHidden(true)
                    Text(L("Girişte otomatik başlat", "Launch at login"))
                        .font(.body)
                    Spacer(minLength: 8)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .help(L("Oturum açıldığında FreeDisplay'i otomatik başlat", "Start FreeDisplay automatically at login"))

            // First-launch hint: suggest enabling launch at login
            if !settings.launchAtLoginPrompted && !settings.launchAtLogin {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundColor(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(L("Girişte otomatik başlatma önerilir", "Launch at login is recommended"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(L("Anladım", "Got it")) {
                        settings.launchAtLoginPrompted = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }

            // Show combined brightness
            Toggle(isOn: $settings.showCombinedBrightness) {
                HStack(spacing: 6) {
                    MenuItemIcon(systemName: "sun.min.fill", color: .yellow)
                        .accessibilityHidden(true)
                    Text(L("Birleşik parlaklığı göster", "Show combined brightness"))
                        .font(.body)
                    Spacer(minLength: 8)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .help(L("Menüde tüm ekranlar için tek bir parlaklık kaydırıcısı göster", "Show a single brightness slider for all displays in the menu"))

            // Check for updates on launch
            Toggle(isOn: $settings.checkUpdatesOnLaunch) {
                HStack(spacing: 6) {
                    MenuItemIcon(systemName: "arrow.clockwise.circle", color: .blue)
                        .accessibilityHidden(true)
                    Text(L("Güncellemeleri otomatik denetle", "Check for updates automatically"))
                        .font(.body)
                    Spacer(minLength: 8)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .help(L("Açılışta ve birkaç saatte bir yeni sürüm olup olmadığını denetle",
                    "Check for a new version at launch and every few hours"))
        }
        .padding(.vertical, 6)
    }
}

// MARK: - DisplayRowView

struct DisplayRowView: View {
    @ObservedObject var display: DisplayInfo
    @State private var isHovered: Bool = false

    let isExpanded: Bool
    let onToggleExpand: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 16)
                    .rotationEffect(Angle(degrees: isExpanded ? 90 : 0))
                    .animation(Disclosure.chevron, value: isExpanded)
                    .accessibilityHidden(true)

                MenuItemIcon(systemName: display.isBuiltin ? "laptopcomputer" : "display", color: .blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(display.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let mode = display.currentDisplayMode {
                        Text(mode.resolutionString)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                if display.isMain {
                    Text(L("Ana", "Main"))
                        .font(.caption2)
                        .foregroundColor(.blue)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.12))
                        .cornerRadius(3)
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture { onToggleExpand() }
            .help(L("Ekran kontrol panelini genişlet", "Expand display controls"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0))
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label(L("Sistem Ayarları'nda Aç", "Open in System Settings"), systemImage: "display")
            }

            Divider()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(display.name, forType: .string)
            } label: {
                Label(L("Ekran Adını Kopyala", "Copy Display Name"), systemImage: "doc.on.doc")
            }
        }
        .accessibilityLabel(L("Ekran: \(display.name)\(display.isMain ? ", ana ekran" : "")\(isExpanded ? ", genişletildi" : ", daraltıldı")", "Display: \(display.name)\(display.isMain ? ", main display" : "")\(isExpanded ? ", expanded" : ", collapsed")"))
        .accessibilityHint(L("Kontrol panelini genişletmek için tıklayın", "Click to expand the control panel"))
        .accessibilityAddTraits(.isButton)
    }
}
