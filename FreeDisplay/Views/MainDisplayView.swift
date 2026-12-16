import SwiftUI

/// Displays the "Set as Main Display" control inside DisplayDetailView.
/// Shows a status row when this display is already main, or a tappable button otherwise.
struct MainDisplayView: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @State private var errorMessage: String?
    @State private var isHovered = false
    @State private var isApplying = false

    var body: some View {
        // Mirror targets share their source's frame and cannot be made the main display directly.
        if !display.isMirrorTarget {
            VStack(alignment: .leading, spacing: 0) {
                if display.isMain {
                    HStack {
                        MenuItemIcon(systemName: "m.circle.fill", color: .blue)
                        Text(L("Mevcut ana ekran", "Current Main Display"))
                            .font(.body)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                } else {
                    HStack {
                        MenuItemIcon(systemName: "m.circle.fill", color: .blue)
                        Text(L("Ana ekran yap", "Set as Main Display"))
                            .font(.body)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(isHovered ? 0.06 : 0))
                    .onHover { isHovered = $0 }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !isApplying else { return }
                        isApplying = true
                        Task { @MainActor in
                            defer { isApplying = false }
                            let success = await ArrangementService.shared.setMainDisplay(
                                display.displayID,
                                frames: displayManager.arrangementFrames
                            )
                            if success {
                                displayManager.refreshDisplays()
                            } else {
                                errorMessage = L("Ana ekran ayarlanamadı", "Couldn't set main display")
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                                    errorMessage = nil
                                }
                            }
                        }
                    }
                }

                if let msg = errorMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }
            }
        }
    }
}
