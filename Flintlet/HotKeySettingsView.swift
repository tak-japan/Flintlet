import AppKit
import SwiftUI

struct HotKeySettingsContent: View {
    @ObservedObject var manager: HotKeyManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Global Hotkey")
                    .font(.callout.weight(.semibold))
                Text("Press this shortcut anywhere to toggle Flintlet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            // 現在のショートカット & 録音ボタン
            HStack(spacing: 10) {
                Button {
                    if manager.isRecording {
                        manager.cancelRecording()
                    } else {
                        manager.startRecording()
                    }
                } label: {
                    let shape = RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)

                    HStack(spacing: 8) {
                        Image(systemName: manager.isRecording ? "record.circle" : "keyboard")
                            .foregroundColor(manager.isRecording ? .accentColor : .secondary)
                        Text(manager.isRecording ? "Press shortcut keys..." : manager.currentShortcut.displayString)
                            .font(.system(.callout, design: manager.isRecording ? .default : .monospaced).weight(.semibold))
                            .foregroundColor(manager.isRecording ? .accentColor : .primary)
                        Spacer()
                        if manager.isRecording {
                            Text("Esc to cancel")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(
                        manager.isRecording
                            ? Color.accentColor.opacity(0.12)
                            : Color(NSColor.textBackgroundColor)
                    )
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(
                            manager.isRecording
                                ? Color.accentColor.opacity(0.55)
                                : Color.primary.opacity(0.11),
                            lineWidth: 1
                        )
                    )
                    .contentShape(shape)
                }
                .buttonStyle(.plain)

                FlatActionButton(
                    title: manager.isRecording ? "Cancel" : "Record",
                    style: manager.isRecording ? .secondary : .primary
                ) {
                    if manager.isRecording {
                        manager.cancelRecording()
                    } else {
                        manager.startRecording()
                    }
                }
            }

            // 競合・バリデーションエラー表示
            if let errorMessage = manager.errorMessage {
                let shape = RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous)

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
                )
            }

            // 定番プリセット
            VStack(alignment: .leading, spacing: 6) {
                Text("Presets")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    ForEach(HotKeyShortcut.presets, id: \.displayString) { preset in
                        SolidChipButton(
                            title: preset.displayString,
                            isAccent: manager.currentShortcut == preset
                        ) {
                            manager.apply(preset)
                        }
                    }
                }
            }

            Text("No Accessibility permission required. Some shortcuts (like ⌘Space) may be reserved by macOS.")
                .font(.caption2)
                .foregroundColor(.secondary)

            FlatActionButton(
                title: "Reset to Default",
                style: .secondary,
                isDisabled: manager.currentShortcut == .defaultShortcut && manager.isRegistered
            ) {
                manager.resetToDefault()
            }
        }
    }
}
