import SwiftUI

struct DisplayModeListView: View {
    /// Not observed: brightness ticks would re-render the whole list. The mode-related fields
    /// are mirrored into state below.
    let display: DisplayInfo
    @State private var modes: [DisplayMode]
    @State private var currentMode: DisplayMode?
    @State private var isMirrorTarget: Bool
    @State private var isSwitching: Bool = false
    @State private var flashModeID: Int32? = nil
    @State private var switchingModeID: Int32? = nil
    @State private var showAllModes: Bool = false
    @State private var errorMessage: String?
    @State private var groupCache = ModeGroupCache()

    init(display: DisplayInfo) {
        self.display = display
        _modes = State(initialValue: display.availableModes)
        _currentMode = State(initialValue: display.currentDisplayMode)
        _isMirrorTarget = State(initialValue: display.isMirrorTarget)
    }

    /// Grouped only when the mode list or the active mode changes, not on every render.
    private var resolutionGroups: [ResolutionGroup] {
        groupCache.groups(for: modes, currentID: currentMode?.id, using: Self.groups(from:currentID:))
    }

    /// Group modes by (resolution + HiDPI), sorted by resolution descending.
    /// Uses orientation-independent bounds so portrait monitors (e.g. 1080×1920) aren't filtered out.
    private static func groups(from modes: [DisplayMode], currentID: Int32?) -> [ResolutionGroup] {
        let base = modes.filter {
            (max($0.width, $0.height) >= 1280 && min($0.width, $0.height) >= 720) || $0.id == currentID
        }

        // Group by resolution + HiDPI
        var grouped: [String: [DisplayMode]] = [:]
        for mode in base {
            let key = "\(mode.width)x\(mode.height)_\(mode.isHiDPI)"
            grouped[key, default: []].append(mode)
        }

        return grouped.map { (key, modes) in
            let sorted = withoutDuplicateTimings(modes, keeping: currentID)
                .sorted { $0.refreshRate > $1.refreshRate }
            return ResolutionGroup(
                width: sorted[0].width,
                height: sorted[0].height,
                isHiDPI: sorted[0].isHiDPI,
                modes: sorted
            )
        }
        .sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return false
        }
    }

    /// Drops modes with the same timing as an earlier one (HDMI sinks can list one timing
    /// twice under different IDs, e.g. at another color depth), which would show as two
    /// identical rate buttons. The active mode is the one kept when it is a duplicate.
    private static func withoutDuplicateTimings(_ modes: [DisplayMode], keeping currentID: Int32?) -> [DisplayMode] {
        var kept: [DisplayMode] = []
        for mode in modes {
            if let index = kept.firstIndex(where: { $0.hasSameTiming(as: mode) }) {
                if mode.id == currentID { kept[index] = mode }
            } else {
                kept.append(mode)
            }
        }
        return kept
    }

    /// Compact: the 4 largest groups, plus the active one when it isn't among them. Behind a
    /// USB-C adapter the largest groups can all be 30 Hz scaled modes, which would push the
    /// mode in use out of view.
    private var visibleGroups: [ResolutionGroup] {
        guard !showAllModes else { return resolutionGroups }
        var visible = Array(resolutionGroups.prefix(4))
        if let active = resolutionGroups.first(where: { $0.activeMode(currentMode) != nil }),
           !visible.contains(where: { $0.id == active.id }) {
            visible.append(active)
        }
        return visible
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text(L("Ekran Modları", "Display Modes"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: { HiDPIService.shared.refreshModes(for: display) }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help(L("Mod listesini yenile", "Refresh mode list"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 2)

            if isMirrorTarget {
                // A mirror target's mode follows its source; mode IDs of one display mean
                // nothing on another.
                Text(L("Bu ekran başka bir ekranı yansıtıyor. Çözünürlüğü kaynak ekrandan değiştirin.",
                       "This display mirrors another display. Change the resolution on the source display."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else if resolutionGroups.isEmpty {
                Text(L("Kullanılabilir ekran modu yok", "No display modes available"))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else {
                // Resolution rows
                ForEach(visibleGroups) { group in
                    ResolutionRow(
                        group: group,
                        currentMode: currentMode,
                        isSwitching: isSwitching,
                        switchingModeID: switchingModeID,
                        flashModeID: flashModeID,
                        onSelectMode: { switchTo($0) }
                    )
                    .transition(Disclosure.content)
                }

                // Toggle button
                if visibleGroups.count < resolutionGroups.count || showAllModes {
                    let total = resolutionGroups.count
                    Button(action: { showAllModes.toggle() }) {
                        HStack(spacing: 4) {
                            Text(showAllModes ? L("Daralt", "Show Less") : L("Tümünü göster (\(total))", "Show all (\(total))"))
                                .font(.caption)
                                .foregroundColor(.accentColor)
                            Image(systemName: showAllModes ? "chevron.up" : "chevron.down")
                                .font(.caption2)
                                .foregroundColor(.accentColor)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                }
            }

            // Error message
            if let msg = errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundColor(.red)
                    Text(msg)
                        .font(.caption2)
                        .foregroundColor(.red)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
                .cornerRadius(6)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
                .transition(Disclosure.content)
            }
        }
        .onReceive(display.$availableModes) { if modes != $0 { modes = $0 } }
        .onReceive(display.$currentDisplayMode) { if currentMode != $0 { currentMode = $0 } }
        .onReceive(display.$isMirrorTarget) { if isMirrorTarget != $0 { isMirrorTarget = $0 } }
    }

    // MARK: - Actions

    private func switchTo(_ mode: DisplayMode) {
        guard !isSwitching else { return }

        // Already active: by ID, or by timing when the list was renumbered.
        if let current = currentMode, mode.id == current.id || mode.hasSameTiming(as: current) {
            withAnimation(.easeInOut(duration: 0.15)) { flashModeID = mode.id }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                withAnimation(.easeInOut(duration: 0.15)) { flashModeID = nil }
            }
            return
        }

        isSwitching = true
        switchingModeID = mode.id
        let displayID = display.displayID
        Task { @MainActor in
            // No second attempt here: setDisplayMode already falls back once, and each extra
            // attempt is another mode change (a blank screen behind an adapter).
            let success = await ResolutionService.shared.setDisplayMode(mode, for: displayID)
            if success {
                try? await Task.sleep(nanoseconds: 300_000_000)
                display.refreshCurrentMode()
                errorMessage = nil
            } else {
                errorMessage = L("\(mode.resolutionString) moduna geçilemedi, tekrar deneyin", "Couldn't switch to \(mode.resolutionString), please try again")
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    errorMessage = nil
                }
            }
            isSwitching = false
            switchingModeID = nil
        }
    }
}

// MARK: - Data model

/// Remembers the groups for the last mode list and active mode (a reference, so reading it in
/// `body` doesn't trigger a re-render).
private final class ModeGroupCache {
    private var modes: [DisplayMode]?
    private var currentID: Int32?
    private var groups: [ResolutionGroup] = []

    func groups(for modes: [DisplayMode], currentID: Int32?,
                using makeGroups: ([DisplayMode], Int32?) -> [ResolutionGroup]) -> [ResolutionGroup] {
        if self.modes != modes || self.currentID != currentID {
            self.modes = modes
            self.currentID = currentID
            groups = makeGroups(modes, currentID)
        }
        return groups
    }
}

private struct ResolutionGroup: Identifiable {
    let width: Int
    let height: Int
    let isHiDPI: Bool
    let modes: [DisplayMode] // sorted by refresh rate descending

    var id: String { "\(width)x\(height)_\(isHiDPI)" }
    var resolutionString: String { "\(width)×\(height)" }
    var hasMultipleRates: Bool { modes.count > 1 }
    var bestMode: DisplayMode { modes[0] }

    /// The active mode within this group: matched by ID, else by timing (a renumbered list
    /// can give the active mode a new ID before this list is reloaded).
    func activeMode(_ current: DisplayMode?) -> DisplayMode? {
        guard let current else { return nil }
        return modes.first { $0.id == current.id } ?? modes.first { $0.hasSameTiming(as: current) }
    }
}

// MARK: - ResolutionRow

private struct ResolutionRow: View {
    let group: ResolutionGroup
    let currentMode: DisplayMode?
    let isSwitching: Bool
    let switchingModeID: Int32?
    let flashModeID: Int32?
    let onSelectMode: (DisplayMode) -> Void

    @State private var isHovered = false
    @State private var showRates = false

    private var isCurrent: Bool {
        activeMode != nil
    }

    private var isAnySwitching: Bool {
        group.modes.contains { $0.id == switchingModeID }
    }

    private var isFlashing: Bool {
        group.modes.contains { $0.id == flashModeID }
    }

    private var activeMode: DisplayMode? {
        group.activeMode(currentMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Resolution row
            HStack(spacing: 6) {
                if isAnySwitching {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 14, height: 14)
                }

                Text(group.resolutionString)
                    .font(.caption)
                    .foregroundColor(isCurrent ? .primary : .secondary)
                    .monospacedDigit()

                if group.isHiDPI {
                    TagBadge(text: "HiDPI", color: .blue)
                }

                // The active rate, else the best one this size offers. Behind a USB-C adapter
                // the largest sizes can be 30 Hz only; show that before it is picked.
                if let active = activeMode {
                    Text(active.refreshRateString)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                } else if group.bestMode.refreshRate > 0 {
                    Text(group.bestMode.refreshRateString)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }

                if isCurrent {
                    Text(L("Mevcut", "Current"))
                        .font(.caption2)
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor)
                        .cornerRadius(4)
                }

                Spacer()

                // Show chevron if multiple refresh rates
                if group.hasMultipleRates {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(showRates ? 90 : 0))
                        .animation(Disclosure.chevron, value: showRates)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(
                isFlashing ? Color.accentColor.opacity(0.25) :
                isCurrent  ? Color.accentColor.opacity(0.10) :
                isHovered  ? Color.primary.opacity(0.06) : Color.clear
            )
            .onHover { isHovered = $0 }
            .opacity(isSwitching && !isAnySwitching ? 0.45 : 1.0)
            .onTapGesture {
                guard !isSwitching else { return }
                if group.hasMultipleRates {
                    showRates.toggle()
                } else {
                    onSelectMode(group.bestMode)
                }
            }

            // Refresh rate picker (expanded)
            if showRates && group.hasMultipleRates {
                RefreshRatePicker(
                    modes: group.modes,
                    activeMode: activeMode,
                    switchingModeID: switchingModeID,
                    onSelect: onSelectMode
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .transition(Disclosure.content)
            }
        }
    }
}

// MARK: - Refresh Rate Picker

private struct RefreshRatePicker: View {
    let modes: [DisplayMode]
    let activeMode: DisplayMode?
    let switchingModeID: Int32?
    let onSelect: (DisplayMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Yenileme Hızı", "Refresh Rate"))
                .font(.caption2)
                .foregroundColor(.secondary)

            // Wraps: HDMI monitors often list ten or more rates, which a single row would
            // squeeze into truncated, unreadable pills.
            FlowLayout(spacing: 2) {
                ForEach(modes) { mode in
                    RatePill(
                        mode: mode,
                        isActive: mode.id == activeMode?.id,
                        isSwitching: switchingModeID == mode.id,
                        onTap: { onSelect(mode) }
                    )
                }
            }
            .padding(2)
            .background(Color.primary.opacity(0.06))
            .cornerRadius(6)
        }
    }
}

/// Places subviews left to right at their ideal size, starting a new row when the next one
/// doesn't fit the proposed width.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = layout(subviews, maxWidth: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = layout(subviews, maxWidth: bounds.width)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func layout(_ subviews: Subviews, maxWidth: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}

private struct RatePill: View {
    let mode: DisplayMode
    let isActive: Bool
    let isSwitching: Bool
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 3) {
                if isSwitching {
                    ProgressView()
                        .scaleEffect(0.4)
                        .frame(width: 10, height: 10)
                }
                Text(mode.refreshRateString)
                    .font(.caption2)
                    .fontWeight(isActive ? .medium : .regular)
                    .foregroundColor(isActive ? .white : .primary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(
                        isActive ? Color.accentColor :
                        isHovered ? Color.primary.opacity(0.06) : Color.clear
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - TagBadge

private struct TagBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundColor(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.12))
            .cornerRadius(3)
    }
}
