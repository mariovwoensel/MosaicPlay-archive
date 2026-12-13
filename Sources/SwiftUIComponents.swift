import AppKit
import Observation
import SwiftUI

// MARK: - Observable HUD State

@MainActor
@Observable
final class ToolbarHUDState {
    var isPlaying: Bool = true
    var anyUnmuted: Bool = false
    var hasLoadedVideos: Bool = false
    var activePreset: LayoutPreset? = .threeCol
    var globalFitMode: FitMode = .fill
    var hasGap: Bool = false
    var hasPool: Bool = false
    var isFullScreen: Bool = false
    var hoveredItemId: String? = nil
}

@MainActor
@Observable
final class ToastHUDState {
    var message: String = ""
}

// MARK: - Floating Top Toolbar (SwiftUI)

struct FloatingToolbarActions {
    var onAdd: () -> Void
    var onPlayPause: () -> Void
    var onRestart: () -> Void
    var onMuteAll: () -> Void
    var onSelectPreset: (LayoutPreset) -> Void
    var onToggleFit: () -> Void
    var onToggleGap: () -> Void
    var onShuffle: () -> Void
    var onToggleFullScreen: () -> Void
}

struct FloatingToolbarView: View {
    let hud: ToolbarHUDState
    let actions: FloatingToolbarActions

    var body: some View {
        HStack(spacing: 4) {
            // Primary + Add pill
            Button(action: actions.onAdd) {
                Text("+ Add")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 14)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(red: 10 / 255, green: 132 / 255, blue: 1.0, opacity: 0.94))
                    )
            }
            .buttonStyle(.plain)
            .help("Add Videos or Folder")

            toolbarDivider

            ToolbarIconButton(
                id: "play",
                systemName: hud.isPlaying ? "pause.fill" : "play.fill",
                tint: .white.opacity(0.94),
                tooltip: "Play / Pause All (Space)",
                hud: hud,
                action: actions.onPlayPause
            )
            ToolbarIconButton(
                id: "restart",
                systemName: "backward.end.fill",
                tint: .white.opacity(0.90),
                tooltip: "Restart All From 0:00 (R)",
                hud: hud,
                action: actions.onRestart
            )
            ToolbarIconButton(
                id: "mute",
                systemName: hud.anyUnmuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                tint: (!hud.anyUnmuted && hud.hasLoadedVideos)
                    ? Color(red: 1.0, green: 105 / 255, blue: 97 / 255, opacity: 0.95)
                    : .white.opacity(0.92),
                tooltip: "Mute / Unmute All (M)",
                hud: hud,
                action: actions.onMuteAll
            )

            toolbarDivider

            HStack(spacing: 5) {
                ForEach(LayoutPreset.allCases) { preset in
                    PresetPillButton(
                        id: "preset:\(preset.rawValue)",
                        title: preset.label,
                        isActive: hud.activePreset == preset,
                        tooltip: preset.tooltip,
                        hud: hud
                    ) {
                        actions.onSelectPreset(preset)
                    }
                }
            }

            toolbarDivider

            ToolbarIconButton(
                id: "fit",
                systemName: hud.globalFitMode == .fit ? "aspectratio" : "rectangle.arrowtriangle.2.outward",
                tint: hud.globalFitMode == .fit
                    ? Color(red: 250 / 255, green: 204 / 255, blue: 21 / 255, opacity: 0.96)
                    : .white.opacity(0.90),
                tooltip: "Toggle Fill (Crop) / Fit Whole Video (C)",
                hud: hud,
                action: actions.onToggleFit
            )
            ToolbarIconButton(
                id: "gap",
                systemName: "square.grid.2x2",
                tint: hud.hasGap
                    ? Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255, opacity: 0.96)
                    : .white.opacity(0.88),
                tooltip: "Toggle Seamless Edge-to-Edge / Thin Divider (G)",
                hud: hud,
                action: actions.onToggleGap
            )
            ToolbarIconButton(
                id: "shuffle",
                systemName: "shuffle",
                tint: hud.hasPool ? .white.opacity(0.90) : .white.opacity(0.35),
                tooltip: "Load Next / Random Videos From Folder Pool (N)",
                hud: hud,
                action: actions.onShuffle
            )
            ToolbarIconButton(
                id: "fullscreen",
                systemName: hud.isFullScreen
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                tint: .white.opacity(0.92),
                tooltip: "Toggle Fullscreen (F)",
                hud: hud,
                action: actions.onToggleFullScreen
            )
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(Color.black.opacity(0.34))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .fixedSize()
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }
}

private struct ToolbarIconButton: View {
    let id: String
    let systemName: String
    let tint: Color
    let tooltip: String
    let hud: ToolbarHUDState
    let action: () -> Void

    private var isHovering: Bool { hud.hoveredItemId == id }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 30, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(isHovering ? 0.12 : 0.0))
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hud.hoveredItemId = id }
            else if hud.hoveredItemId == id { hud.hoveredItemId = nil }
        }
        .help(tooltip)
    }
}

private struct PresetPillButton: View {
    let id: String
    let title: String
    let isActive: Bool
    let tooltip: String
    let hud: ToolbarHUDState
    let action: () -> Void

    private var isHovering: Bool { hud.hoveredItemId == id }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isActive ? .white : .white.opacity(0.82))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minWidth: 50, minHeight: 26, maxHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isActive
                                ? Color(red: 10 / 255, green: 132 / 255, blue: 1.0, opacity: 0.40)
                                : Color.white.opacity(isHovering ? 0.14 : 0.07)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isActive
                                ? Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255, opacity: 0.72)
                                : Color.clear,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hud.hoveredItemId = id }
            else if hud.hoveredItemId == id { hud.hoveredItemId = nil }
        }
        .help(tooltip)
    }
}

// MARK: - Native About Window View (SwiftUI)

struct AboutMosaicPlayView: View {
    let appIcon: NSImage?
    let appName: String
    let versionText: String
    let subtitleText: String

    var body: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            if let icon = appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 88, height: 88)
            }
            Text(appName)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white.opacity(0.96))
                .padding(.top, 6)

            Text(versionText)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.white.opacity(0.64))

            Text(subtitleText)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 20)
        .frame(width: 280, height: 234)
        .background(.ultraThinMaterial)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Bottom Toast HUD (SwiftUI)

struct ToastHUDView: View {
    let toast: ToastHUDState

    var body: some View {
        Text(toast.message)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.95))
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule(style: .continuous).fill(Color.black.opacity(0.36)))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .fixedSize()
            .ignoresSafeArea()
            .environment(\.colorScheme, .dark)
    }
}
