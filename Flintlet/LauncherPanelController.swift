import AppKit
import Combine
import QuartzCore
import SwiftUI

private struct SavedPanelOffset: Codable, Equatable, Sendable {
    var centerXOffset: Double
    var topOffsetFromVisibleMaxY: Double
}

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: LauncherPanelController.panelWidth, height: 220),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = true
        // 背景ドラッグを無効化してファイル・フォルダボタンの取りこぼしを防ぐ。
        // ウィンドウ移動はヘッダー余白と上端の WindowDragArea で行う。
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
    }
}

@MainActor
final class LauncherPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 680
    private static let savedOffsetKey = "flintlet.panelOffset"

    private let engine: LauncherEngine
    private let hotKeyManager: HotKeyManager
    private let panel = LauncherPanel()
    private let hostingController: NSHostingController<ContentView>
    private var keyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    private var anchoredTopY: CGFloat?
    private var lastContentHeight: CGFloat = 220
    private var resizeScheduled = false
    private var isApplyingProgrammaticFrame = false
    private var savedOffset: SavedPanelOffset?
    private var hasPendingOffsetSave = false
    private var saveOffsetTask: Task<Void, Never>?
    private weak var activeOpenPanel: NSOpenPanel?

    private var hasModalOrSheet: Bool {
        NSApp.modalWindow != nil || panel.attachedSheet != nil
    }

    init(engine: LauncherEngine, hotKeyManager: HotKeyManager) {
        self.engine = engine
        self.hotKeyManager = hotKeyManager
        self.hostingController = NSHostingController(
            rootView: ContentView(engine: engine, hotKeyManager: hotKeyManager)
        )
        self.savedOffset = Self.loadSavedOffset()
        super.init()

        // AppKit 既定の左下基準リサイズを止めて、上端固定で伸縮させる
        hostingController.sizingOptions = []
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor

        let containerView = FileDropContainerView(
            frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 220)
        )
        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.clear.cgColor
        containerView.canAcceptFileDrop = { [weak engine] in
            guard let engine else { return false }
            return !engine.isShowingSettings && !engine.isExecutingFileOperation && !engine.isFilePickerOpen
        }
        containerView.onFileDragStateChange = { [weak engine] isActive in
            engine?.updateFileDropTarget(isActive: isActive, source: .panel)
        }
        containerView.onDropFileURLs = { [weak engine] urls in
            engine?.handleDroppedFiles(urls)
        }

        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: containerView.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        panel.contentView = containerView
        panel.delegate = self

        engine.onRequestOpenFilePicker = { [weak self] in
            self?.openFilePicker()
        }

        engine.$bringToKeyTrigger
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.panel.isVisible else { return }
                self.panel.makeKeyAndOrderFront(nil)
            }
            .store(in: &cancellables)

        engine.layoutDidChange
            .sink { [weak self] _ in
                self?.scheduleResize()
            }
            .store(in: &cancellables)

        hotKeyManager.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleResize()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(engine.$isShowingSettings, engine.$selectedSettingsTab)
            .sink { [weak self] isShowing, tab in
                guard let self else { return }
                if !isShowing || tab != .hotkey {
                    self.hotKeyManager.cancelRecording()
                }
            }
            .store(in: &cancellables)
    }

    func toggle() {
        if panel.isVisible && panel.isOnActiveSpace {
            hide()
        } else {
            show()
        }
    }

    func show() {
        engine.refreshAutoContextFromFrontmost()

        let targetHeight = measureContentHeight()
        positionOnActiveScreen(height: targetHeight)
        installKeyMonitor()

        // NSApp.activate を呼ばないので、裏のアプリのアクティブ状態と Context が維持される
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        if !engine.isShowingSettings {
            engine.focusTrigger += 1
        }
        scheduleResize()
    }

    func hide() {
        flushPendingOffsetSave()
        hotKeyManager.cancelRecording()
        engine.closeHeaderMenu()
        engine.resetFileDropTarget()
        if engine.isShowingSettings && engine.deletingModel == nil {
            engine.closeSettings(shouldRefocus: false)
        }
        removeKeyMonitor()
        if let sheet = activeOpenPanel {
            activeOpenPanel = nil
            engine.setFilePickerOpen(false)
            if panel.attachedSheet === sheet {
                panel.endSheet(sheet, returnCode: .cancel)
            } else {
                sheet.cancel(nil)
            }
        }
        panel.orderOut(nil)
    }

    func resetPosition() {
        saveOffsetTask?.cancel()
        saveOffsetTask = nil
        hasPendingOffsetSave = false
        savedOffset = nil
        UserDefaults.standard.removeObject(forKey: Self.savedOffsetKey)
        if panel.isVisible {
            positionOnActiveScreen(height: measureContentHeight())
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingProgrammaticFrame, panel.isVisible else { return }
        anchoredTopY = panel.frame.maxY
        captureOffsetFromCurrentFrame()
        scheduleSaveOffset()
    }

    func windowDidResignKey(_ notification: Notification) {
        hotKeyManager.cancelRecording()
        guard panel.isVisible else { return }
        if hasModalOrSheet || engine.shouldKeepPanelVisible {
            return
        }
        hide()
    }

    // MARK: - Sizing & Positioning (Top-edge anchored)

    private func setFrameProgrammatically(_ frame: NSRect, display: Bool) {
        isApplyingProgrammaticFrame = true
        defer { isApplyingProgrammaticFrame = false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(frame, display: display)
        panel.contentView?.layoutSubtreeIfNeeded()
        if display {
            panel.displayIfNeeded()
        }
        CATransaction.commit()
        if panel.hasShadow {
            panel.invalidateShadow()
        }
    }

    private func scheduleResize() {
        guard panel.isVisible, !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            self.updateHeightIfNeeded()
        }
    }

    private func measureContentHeight() -> CGFloat {
        let fitted = hostingController.sizeThatFits(
            in: CGSize(width: Self.panelWidth, height: 1200)
        )
        return max(120, ceil(fitted.height))
    }

    private func positionOnActiveScreen(height: CGFloat) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let visible = screen?.visibleFrame else {
            let frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: height)
            setFrameProgrammatically(frame, display: true)
            panel.center()
            anchoredTopY = panel.frame.maxY
            lastContentHeight = height
            return
        }

        let clampedHeight = min(height, max(120, visible.height - 48))
        let x: CGFloat
        let y: CGFloat

        if let offset = savedOffset {
            let rawX = visible.midX + CGFloat(offset.centerXOffset) - Self.panelWidth / 2
            let minX = visible.minX + 8
            let maxX = max(minX, visible.maxX - Self.panelWidth - 8)
            x = round(min(max(rawX, minX), maxX))

            let rawTopY = visible.maxY - CGFloat(offset.topOffsetFromVisibleMaxY)
            let maxTopY = visible.maxY - 8
            let minTopY = min(maxTopY, visible.minY + clampedHeight + 8)
            let topY = round(min(max(rawTopY, minTopY), maxTopY))
            y = topY - clampedHeight
        } else {
            x = round(visible.midX - Self.panelWidth / 2)
            let preferredTopY = visible.maxY - round(visible.height * 0.22)
            y = max(visible.minY + 24, preferredTopY - clampedHeight)
        }

        anchoredTopY = y + clampedHeight
        lastContentHeight = clampedHeight
        setFrameProgrammatically(
            NSRect(x: x, y: y, width: Self.panelWidth, height: clampedHeight),
            display: true
        )
    }

    private func updateHeightIfNeeded() {
        guard panel.isVisible else { return }
        let targetHeight = measureContentHeight()
        let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let maxScreenHeight = visible.map { max(120, $0.height - 24) } ?? targetHeight
        let clampedHeight = min(targetHeight, maxScreenHeight)

        var topY = anchoredTopY ?? panel.frame.maxY
        if let visible {
            let maxTopY = visible.maxY - 8
            let minTopY = min(maxTopY, visible.minY + clampedHeight + 16)
            topY = min(max(topY, minTopY), maxTopY)
        }

        let newOriginY = round(topY - clampedHeight)
        let newFrame = NSRect(
            x: panel.frame.origin.x,
            y: newOriginY,
            width: Self.panelWidth,
            height: clampedHeight
        )

        guard abs(newFrame.height - panel.frame.height) >= 0.5
            || abs(newFrame.origin.y - panel.frame.origin.y) >= 0.5 else {
            return
        }
        lastContentHeight = clampedHeight
        setFrameProgrammatically(newFrame, display: true)
    }

    // MARK: - Position Persistence

    private func captureOffsetFromCurrentFrame() {
        guard let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return
        }
        savedOffset = SavedPanelOffset(
            centerXOffset: Double(panel.frame.midX - visible.midX),
            topOffsetFromVisibleMaxY: Double(visible.maxY - panel.frame.maxY)
        )
        hasPendingOffsetSave = true
    }

    private func scheduleSaveOffset() {
        saveOffsetTask?.cancel()
        saveOffsetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persistOffset()
        }
    }

    private func flushPendingOffsetSave() {
        saveOffsetTask?.cancel()
        saveOffsetTask = nil
        if hasPendingOffsetSave {
            persistOffset()
        }
    }

    private func persistOffset() {
        hasPendingOffsetSave = false
        guard let savedOffset,
              let data = try? JSONEncoder().encode(savedOffset) else { return }
        UserDefaults.standard.set(data, forKey: Self.savedOffsetKey)
    }

    private static func loadSavedOffset() -> SavedPanelOffset? {
        guard let data = UserDefaults.standard.data(forKey: savedOffsetKey) else {
            return nil
        }
        return try? JSONDecoder().decode(SavedPanelOffset.self, from: data)
    }

    // MARK: - Keyboard Navigation & Shortcuts (Recording & IME-safe)

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Swift 6 の Sendable 警告を避けるため、値型だけ取り出してから MainActor へ渡す
            let keyCode = event.keyCode
            let flagsRaw = event.modifierFlags.rawValue
            let chars = event.charactersIgnoringModifiers?.lowercased()
            let isRepeat = event.isARepeat

            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.handleKeyDown(
                    keyCode: keyCode,
                    flagsRaw: flagsRaw,
                    chars: chars,
                    isRepeat: isRepeat
                )
            }
            return consumed ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handleKeyDown(
        keyCode: UInt16,
        flagsRaw: UInt,
        chars: String?,
        isRepeat: Bool
    ) -> Bool {
        guard panel.isVisible, !hasModalOrSheet else { return false }

        // ホットキー録音中は HotKeyManager 側のモニターにすべてのキーを譲る
        if hotKeyManager.isRecording {
            return false
        }

        let mods = NSEvent.ModifierFlags(rawValue: flagsRaw)
            .intersection([.command, .option, .control, .shift])

        // 1. ⌘, でパネル内 Settings を開閉
        if mods == [.command] && (chars == "," || (chars == nil && keyCode == KeyCode.comma)) {
            if isRepeat { return true }
            engine.toggleSettings(defaultTab: hotKeyManager.isRegistered ? .models : .hotkey)
            return true
        }

        // 2. ⌘⇧C で応答全体（File Ops 中はコマンド）をワンキーコピー（空時はビープ防止で消費）
        if !engine.isShowingSettings,
           mods == [.command, .shift],
           (chars == "c" || (chars == nil && keyCode == KeyCode.c)) {
            if !isRepeat {
                if engine.isFileOpsMode {
                    _ = engine.copyCurrentFileCommand()
                } else {
                    _ = engine.copyResponse()
                }
            }
            return true
        }

        // 日本語 IME 変換中は確定・候補移動・閉じ操作をすべて IME に譲る
        if isComposingText {
            return false
        }

        if let editAction = standardEditAction(for: keyCode, mods: mods, chars: chars) {
            if let responder = panel.firstResponder,
               responder.tryToPerform(editAction, with: nil) {
                return true
            }
            return false
        }

        // ⌘⇧P で Panel / Pinned モードを切替
        if mods == [.command, .shift],
           (chars == "p" || (chars == nil && keyCode == KeyCode.p)) {
            if !isRepeat {
                engine.togglePanelMode()
            }
            return true
        }

        // 3. Esc の段階的キャンセル・クローズ
        if keyCode == KeyCode.escape && mods.isEmpty {
            return handleEscape()
        }

        // ⌘O でファイル選択ダイアログ / ⌘⇧F で Finder 選択取り込み（Setup カード表示中も有効）
        if !engine.isShowingSettings {
            if mods == [.command],
               (chars == "o" || (chars == nil && keyCode == KeyCode.o)) {
                if !isRepeat {
                    engine.openFilePicker()
                }
                return true
            }
            if mods == [.command, .shift],
               (chars == "f" || (chars == nil && keyCode == KeyCode.f)) {
                if !isRepeat {
                    engine.importFinderSelection()
                }
                return true
            }
            if mods == [.command, .shift],
               (chars == "l" || (chars == nil && keyCode == KeyCode.l)) {
                if !isRepeat {
                    engine.analyzeClipboardLog()
                }
                return true
            }
        }

        // Settings や AI セットアップカード表示中は、カスタムモデル入力欄などの通常操作を邪魔しない
        guard !engine.isShowingSettings && (engine.isFileOpsMode || !engine.shouldShowSetupCard) else {
            return false
        }

        // 4. @ 候補表示中の矢印キー / Tab / →（末尾時フォルダ展開）
        if engine.isShowingFileQuery && !engine.fileSuggestions.isEmpty && mods.isEmpty {
            if activeEditableTextView != nil {
                switch keyCode {
                case KeyCode.downArrow:
                    engine.selectNextFileSuggestion()
                    return true
                case KeyCode.upArrow:
                    engine.selectPreviousFileSuggestion()
                    return true
                case KeyCode.tab:
                    return engine.confirmSelectedFileSuggestion()
                case KeyCode.rightArrow:
                    if let textView = activeEditableTextView,
                       isCaretAtEnd(of: textView),
                       engine.browseSelectedFolder() {
                        return true
                    }
                default:
                    break
                }
            }
        }

        // 5. Enter / ⌘↩ 送信と候補確定（File Ops モードでは Swift Fast Path を実行）
        if keyCode == KeyCode.returnKey || keyCode == KeyCode.keypadEnter {
            guard activeEditableTextView != nil else { return false }

            if mods == [.command] {
                if !isRepeat {
                    if engine.isFileOpsMode {
                        engine.executeCurrentFileOperation()
                    } else {
                        triggerSendIfPossible()
                    }
                }
                return true
            }

            if mods.isEmpty {
                if engine.isShowingFileQuery && engine.hasNavigatedFileSuggestions,
                   engine.confirmSelectedFileSuggestion() {
                    return true
                }
                if !isRepeat {
                    if engine.isFileOpsMode {
                        if let batch = engine.readyFileOperationPlan, !batch.requiresCommandConfirm {
                            engine.executeCurrentFileOperation()
                        }
                    } else {
                        triggerSendIfPossible()
                    }
                }
                return true
            }
        }

        return false
    }

    private func handleEscape() -> Bool {
        if engine.openHeaderMenu != nil {
            engine.closeHeaderMenu()
            return true
        }
        if engine.isShowingFileQuery {
            engine.clearFileSuggestions()
            return true
        }
        if engine.isShowingSettings {
            if engine.deletingModel == nil {
                engine.closeSettings()
            }
            return true
        }
        if !engine.isFileOpsMode && engine.isLoading {
            engine.cancelRequest(showCancelledMessage: true)
            return true
        }
        if engine.panelMode == .pinned {
            engine.setPanelMode(.panel)
            return true
        }
        hide()
        return true
    }

    private func triggerSendIfPossible() {
        guard !engine.isLoading,
              !engine.selectedModel.isEmpty,
              !engine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        engine.sendToOllama()
    }

    private var isComposingText: Bool {
        guard let textView = panel.firstResponder as? NSTextView else { return false }
        return textView.hasMarkedText()
    }

    private var activeEditableTextView: NSTextView? {
        guard let textView = panel.firstResponder as? NSTextView,
              textView.isEditable else { return nil }
        return textView
    }

    private func isCaretAtEnd(of textView: NSTextView) -> Bool {
        let selectedRange = textView.selectedRange()
        guard selectedRange.length == 0 else { return false }
        return selectedRange.location >= (textView.string as NSString).length
    }

    private enum KeyCode {
        static let a: UInt16 = 0
        static let z: UInt16 = 6
        static let x: UInt16 = 7
        static let c: UInt16 = 8
        static let v: UInt16 = 9
        static let returnKey: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let tab: UInt16 = 48
        static let escape: UInt16 = 53
        static let rightArrow: UInt16 = 124
        static let downArrow: UInt16 = 125
        static let upArrow: UInt16 = 126
        static let comma: UInt16 = 43
        static let f: UInt16 = 3
        static let l: UInt16 = 37
        static let o: UInt16 = 31
        static let p: UInt16 = 35
    }

    private func standardEditAction(
        for keyCode: UInt16,
        mods: NSEvent.ModifierFlags,
        chars: String?
    ) -> Selector? {
        if mods == [.command] {
            if chars == "c" || (chars == nil && keyCode == KeyCode.c) { return #selector(NSText.copy(_:)) }
            if chars == "x" || (chars == nil && keyCode == KeyCode.x) { return #selector(NSText.cut(_:)) }
            if chars == "v" || (chars == nil && keyCode == KeyCode.v) { return #selector(NSText.paste(_:)) }
            if chars == "a" || (chars == nil && keyCode == KeyCode.a) { return #selector(NSText.selectAll(_:)) }
            if chars == "z" || (chars == nil && keyCode == KeyCode.z) { return Selector(("undo:")) }
        } else if mods == [.command, .shift] {
            if chars == "z" || (chars == nil && keyCode == KeyCode.z) { return Selector(("redo:")) }
        }
        return nil
    }

    func openFilePicker() {
        guard panel.isVisible,
              !engine.isShowingSettings,
              !engine.isExecutingFileOperation,
              !engine.isFilePickerOpen,
              !hasModalOrSheet else {
            return
        }

        engine.closeHeaderMenu()
        engine.clearFileSuggestions()
        panel.makeKeyAndOrderFront(nil)

        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = true
        openPanel.resolvesAliases = false
        openPanel.treatsFilePackagesAsDirectories = false
        openPanel.showsHiddenFiles = false
        openPanel.prompt = "Insert"
        openPanel.message = "Select files or folders to insert into Flintlet."

        activeOpenPanel = openPanel
        engine.setFilePickerOpen(true)
        openPanel.beginSheetModal(for: panel) { [weak self, weak openPanel] response in
            MainActor.assumeIsolated {
                guard let self, self.activeOpenPanel === openPanel else { return }
                self.activeOpenPanel = nil
                self.engine.setFilePickerOpen(false)

                if response == .OK, let urls = openPanel?.urls {
                    self.engine.insertFilePaths(urls, sourceLabel: "from picker")
                } else if self.panel.isVisible {
                    self.panel.makeKeyAndOrderFront(nil)
                    self.engine.focusTrigger += 1
                }
            }
        }
    }
}

@MainActor
private final class FileDropContainerView: NSView {
    var canAcceptFileDrop: (() -> Bool)?
    var onFileDragStateChange: ((Bool) -> Void)?
    var onDropFileURLs: (([URL]) -> Void)?

    private var isHandlingFileDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyCornerMask()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        applyCornerMask()
        registerForDraggedTypes([.fileURL])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyCornerMask()
    }

    override func layout() {
        super.layout()
        applyCornerMask()
    }

    private func applyCornerMask() {
        guard let layer else { return }
        layer.backgroundColor = NSColor.clear.cgColor
        layer.isOpaque = false
        layer.cornerRadius = FlatDesign.panelRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
    }

    private func hasAcceptedFileURLs(from sender: any NSDraggingInfo) -> Bool {
        guard canAcceptFileDrop?() == true else { return false }
        return sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }

    private func acceptedFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        guard canAcceptFileDrop?() == true else { return [] }
        return FileDropHelper.extractFileURLs(from: sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasAcceptedFileURLs(from: sender) else {
            isHandlingFileDrag = false
            return []
        }
        isHandlingFileDrag = true
        onFileDragStateChange?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasAcceptedFileURLs(from: sender) else {
            if isHandlingFileDrag {
                isHandlingFileDrag = false
                onFileDragStateChange?(false)
            }
            return []
        }
        if !isHandlingFileDrag {
            isHandlingFileDrag = true
            onFileDragStateChange?(true)
        }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
        }
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard canAcceptFileDrop?() == true else {
            if isHandlingFileDrag {
                isHandlingFileDrag = false
                onFileDragStateChange?(false)
            }
            return false
        }
        return isHandlingFileDrag || hasAcceptedFileURLs(from: sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = acceptedFileURLs(from: sender)
        isHandlingFileDrag = false
        onFileDragStateChange?(false)
        guard !urls.isEmpty else { return false }
        onDropFileURLs?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
        }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
        }
    }
}
