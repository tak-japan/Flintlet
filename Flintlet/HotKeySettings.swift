import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

struct HotKeyShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultShortcut = HotKeyShortcut(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey)
    )

    static let presets: [HotKeyShortcut] = [
        HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | cmdKey)),
        HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey)),
        HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
    ]

    var displayString: String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        result += Self.keyName(for: keyCode)
        return result
    }

    var isFunctionKey: Bool {
        Self.functionKeyCodes.contains(keyCode)
    }

    var isValid: Bool {
        if Self.modifierKeyCodes.contains(keyCode) { return false }
        let hasPrimaryModifier = (modifiers & UInt32(cmdKey | optionKey | controlKey)) != 0
        return hasPrimaryModifier || isFunctionKey
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let masked = flags.intersection([.control, .option, .shift, .command])
        var carbon: UInt32 = 0
        if masked.contains(.control) { carbon |= UInt32(controlKey) }
        if masked.contains(.option) { carbon |= UInt32(optionKey) }
        if masked.contains(.shift) { carbon |= UInt32(shiftKey) }
        if masked.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }

    static func isModifierOnly(_ keyCode: UInt32) -> Bool {
        modifierKeyCodes.contains(keyCode)
    }

    private static let modifierKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand),
        UInt32(kVK_Shift), UInt32(kVK_RightShift),
        UInt32(kVK_Option), UInt32(kVK_RightOption),
        UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock), UInt32(kVK_Function)
    ]

    private static let functionKeyCodes: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
        UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
        UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
        UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
        UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20)
    ]

    private static let specialKeyNames: [UInt32: String] = [
        UInt32(kVK_Space): "Space",
        UInt32(kVK_Return): "↩",
        UInt32(kVK_ANSI_KeypadEnter): "⌤",
        UInt32(kVK_Tab): "⇥",
        UInt32(kVK_Escape): "⎋",
        UInt32(kVK_Delete): "⌫",
        UInt32(kVK_ForwardDelete): "⌦",
        UInt32(kVK_LeftArrow): "←",
        UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑",
        UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_Home): "↖",
        UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞",
        UInt32(kVK_PageDown): "⇟",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20"
    ]

    private static func keyName(for keyCode: UInt32) -> String {
        if let special = specialKeyNames[keyCode] {
            return special
        }
        if let translated = translateKeyCode(keyCode) {
            return translated
        }
        return "Key\(keyCode)"
    }

    private static func translateKeyCode(_ keyCode: UInt32) -> String? {
        guard let unmanagedSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource() else {
            return nil
        }
        let inputSource = unmanagedSource.takeRetainedValue()
        guard let rawLayoutPtr = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }

        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutPtr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else {
            return nil
        }

        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var actualLength = 0

        let status = UCKeyTranslate(
            layout,
            UInt16(keyCode),
            UInt16(kUCKeyActionDisplay),
            0,
            UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            chars.count,
            &actualLength,
            &chars
        )

        guard status == noErr, actualLength > 0 else {
            return nil
        }

        let result = String(utf16CodeUnits: chars, count: actualLength)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result.uppercased()
    }
}

@MainActor
final class HotKeyManager: ObservableObject {
    private static let defaultsKey = "flintlet.globalHotKey"

    @Published private(set) var currentShortcut: HotKeyShortcut
    @Published private(set) var isRegistered: Bool = false
    @Published private(set) var isRecording: Bool = false
    @Published var errorMessage: String?

    private let onTrigger: @Sendable () -> Void
    private var hotKey: GlobalHotKey?
    private var keyMonitor: Any?
    private var isSuspended = false

    init(onTrigger: @escaping @Sendable () -> Void) {
        self.onTrigger = onTrigger
        self.currentShortcut = Self.load()
    }

    func start() {
        isSuspended = false
        let success = registerHotKey(currentShortcut)
        errorMessage = success ? nil : "\(currentShortcut.displayString) is already in use by another app."
    }

    func stop() {
        removeKeyMonitor()
        isRecording = false
        isSuspended = false
        hotKey?.unregister()
        hotKey = nil
    }

    func startRecording() {
        guard !isRecording else { return }
        errorMessage = nil
        isRecording = true
        suspend()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Swift 6 の Sendable 警告を避けるため、値型だけ取り出してから MainActor へ渡す
            let keyCode = UInt32(event.keyCode)
            let flagsRaw = event.modifierFlags.rawValue
            let isRepeat = event.isARepeat
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.handleRecordedKey(
                    keyCode: keyCode,
                    flagsRaw: flagsRaw,
                    isRepeat: isRepeat
                )
            }
            return consumed ? nil : event
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        removeKeyMonitor()
        isRecording = false
        resume()
    }

    @discardableResult
    func apply(_ shortcut: HotKeyShortcut) -> Bool {
        removeKeyMonitor()
        isRecording = false
        isSuspended = false
        errorMessage = nil

        if shortcut == currentShortcut && hotKey != nil && isRegistered {
            return true
        }

        let previous = currentShortcut
        if registerHotKey(shortcut) {
            currentShortcut = shortcut
            Self.save(shortcut)
            return true
        } else {
            errorMessage = "\(shortcut.displayString) is already in use by another app."
            if shortcut != previous {
                // 新しいキーが競合していたら、元のホットキーへ戻して使える状態を保つ
                _ = registerHotKey(previous)
            }
            return false
        }
    }

    func resetToDefault() {
        apply(.defaultShortcut)
    }

    // MARK: - Internal helpers

    private func suspend() {
        isSuspended = true
        hotKey?.unregister()
        hotKey = nil
    }

    private func resume() {
        guard isSuspended else { return }
        isSuspended = false
        let success = registerHotKey(currentShortcut)
        if !success && errorMessage == nil {
            errorMessage = "\(currentShortcut.displayString) is already in use by another app."
        }
    }

    private func registerHotKey(_ shortcut: HotKeyShortcut) -> Bool {
        hotKey?.unregister()
        hotKey = nil

        let instance = GlobalHotKey(
            keyCode: shortcut.keyCode,
            modifiers: shortcut.modifiers,
            onPressed: onTrigger
        )
        if instance.register() {
            hotKey = instance
            isRegistered = true
            return true
        } else {
            isRegistered = false
            return false
        }
    }

    private func handleRecordedKey(keyCode: UInt32, flagsRaw: UInt, isRepeat: Bool) -> Bool {
        guard isRecording else { return false }
        if isRepeat { return true }
        if HotKeyShortcut.isModifierOnly(keyCode) { return true }

        let modifiers = HotKeyShortcut.carbonModifiers(from: NSEvent.ModifierFlags(rawValue: flagsRaw))

        // 修飾キーなしの Esc は録音キャンセル
        if keyCode == UInt32(kVK_Escape) && modifiers == 0 {
            cancelRecording()
            return true
        }

        let candidate = HotKeyShortcut(keyCode: keyCode, modifiers: modifiers)
        guard candidate.isValid else {
            errorMessage = "Include ⌘, ⌥, or ⌃ (or use an F-key). Press Esc to cancel."
            return true
        }

        apply(candidate)
        return true
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private static func load() -> HotKeyShortcut {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode(HotKeyShortcut.self, from: data),
              saved.isValid else {
            return .defaultShortcut
        }
        return saved
    }

    private static func save(_ shortcut: HotKeyShortcut) {
        guard let data = try? JSONEncoder().encode(shortcut) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
