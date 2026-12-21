import AppKit
import SwiftUI

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableNSView {
        DraggableNSView()
    }

    func updateNSView(_ nsView: DraggableNSView, context: Context) {}

    final class DraggableNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

enum FlatDesign {
    static let panelRadius: CGFloat = 16
    static let cardRadius: CGFloat = 12
    static let inputRadius: CGFloat = 12
    static let menuRadius: CGFloat = 11
    static let rowRadius: CGFloat = 10
    static let codeRadius: CGFloat = 8
    static let menuItemRadius: CGFloat = 7
    static let pillHeight: CGFloat = 24
    static let menuRowHeight: CGFloat = 26
    static let menuHeaderHeight: CGFloat = 18
    static let menuDividerHeight: CGFloat = 9
    static let menuPadding: CGFloat = 5
    static let maxContextMenuInnerHeight: CGFloat = 340
    static let maxModelMenuInnerHeight: CGFloat = 280
}

private struct HeaderAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: [HeaderMenu: CGRect] = [:]

    static func reduce(value: inout [HeaderMenu: CGRect], nextValue: () -> [HeaderMenu: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

struct ContentView: View {
    @ObservedObject var engine: LauncherEngine
    @ObservedObject var hotKeyManager: HotKeyManager
    @State private var isPromptFocused: Bool = false
    @State private var headerMenuFrames: [HeaderMenu: CGRect] = [:]

    private let panelWidth: CGFloat = LauncherPanelController.panelWidth
    private static let coordinateSpaceName = "flintletPanelSpace"

    var body: some View {
        ZStack(alignment: .topLeading) {
            mainPanel

            if let openMenu = engine.openHeaderMenu, !engine.isShowingSettings {
                floatingHeaderMenu(openMenu)
            }
        }
        .frame(width: panelWidth, alignment: .topLeading)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .onPreferenceChange(HeaderAnchorPreferenceKey.self) { frames in
            headerMenuFrames = frames
        }
        .onChange(of: engine.focusTrigger) { _, _ in
            if !engine.isShowingSettings {
                isPromptFocused = true
            }
        }
    }

    // MARK: - Main Panel Shell

    private var mainPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 上端の細いドラッグ帯（ボタンや候補行には一切重ならない）
            WindowDragArea()
                .frame(maxWidth: .infinity)
                .frame(height: 8)

            VStack(alignment: .leading, spacing: 10) {
                headerBar

                panelBodyContent
                    .overlay {
                        // ヘッダー自体は操作可能なまま、メニュー展開中に本文側クリックで閉じる
                        if engine.openHeaderMenu != nil && !engine.isShowingSettings {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    engine.closeHeaderMenu()
                                }
                        }
                    }
            }
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .padding(.bottom, 12)
        }
        .frame(width: panelWidth)
        .background(Color(NSColor.windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.panelRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
        .overlay {
            if engine.isDropTargeted && !engine.isShowingSettings {
                RoundedRectangle(cornerRadius: FlatDesign.panelRadius, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(.accentColor)
                            Text("Drop files or folders to insert")
                                .font(.callout.weight(.semibold))
                                .foregroundColor(.accentColor)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color(NSColor.windowBackgroundColor).opacity(0.95))
                        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var panelBodyContent: some View {
        if engine.isShowingSettings {
            UnifiedSettingsCard(engine: engine, hotKeyManager: hotKeyManager)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                inputBar
                if let notice = engine.fileImportNotice {
                    fileImportNoticeBanner(notice)
                }

                if engine.shouldShowSetupCard && !engine.isFileOpsMode {
                    OllamaSetupCard(engine: engine)
                } else {
                    if engine.isShowingFileQuery {
                        fileSuggestionsCard
                    } else if engine.isFileOpsMode {
                        fileOpsChipsRow
                    } else {
                        quickActionsSections
                    }

                    if engine.isFileOpsMode {
                        if shouldShowFileOpsCard {
                            fileOpsCard
                        }
                    } else if !engine.responseText.isEmpty || engine.isLoading || !engine.statusText.isEmpty {
                        responseCard
                    }
                }

                footerHintBar
            }
        }
    }
    
    private func fileImportNoticeBanner(_ notice: FileImportNotice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: notice.isError ? "exclamationmark.triangle" : "info.circle")
                .font(.caption)
                .foregroundColor(notice.isError ? .orange : .accentColor)
            Text(notice.message)
                .font(.caption)
                .foregroundColor(notice.isError ? .orange : .secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if notice.offersAutomationSettings {
                FlatActionButton(title: "Open Settings", style: .secondary) {
                    engine.openAutomationSettings()
                }
            }
            Button {
                engine.dismissFileImportNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((notice.isError ? Color.orange : Color.accentColor).opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)
                .strokeBorder((notice.isError ? Color.orange : Color.accentColor).opacity(0.30), lineWidth: 1)
        )
    }
    // MARK: - Header (Rounded Flat Capsules)

    private var headerBar: some View {
        HStack(spacing: 6) {
            headerPillButton(
                isActive: engine.openHeaderMenu == .context,
                isDisabled: !engine.canToggleSettings,
                helpText: "Switch app context"
            ) {
                engine.toggleHeaderMenu(.context)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: engine.isGeneralContext ? "globe" : "macwindow")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(engine.openHeaderMenu == .context ? .accentColor : .secondary)
                    Text(engine.contextDisplayName)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(engine.openHeaderMenu == .context ? .accentColor : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 115, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(engine.openHeaderMenu == .context ? .accentColor : .secondary)
                }
            }
            .background(headerAnchorReader(for: .context))

            headerPillButton(
                isActive: engine.isFileOpsMode,
                isDisabled: !engine.canToggleSettings || engine.isExecutingFileOperation,
                helpText: engine.isFileOpsMode
                    ? "Switch back to AI mode"
                    : "File Operations (runs locally in Swift)"
            ) {
                engine.toggleFileOpsMode()
                refocusPrompt()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: engine.isFileOpsMode ? "folder.fill" : "folder")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(engine.isFileOpsMode ? .accentColor : .secondary)
                    Text("File Operations")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(engine.isFileOpsMode ? .accentColor : .primary)
                        .lineLimit(1)
                }
            }

            WindowDragArea()
                .frame(minWidth: 12, maxWidth: .infinity)
                .frame(height: FlatDesign.pillHeight)

            if !engine.availableModels.isEmpty && !engine.isShowingSettings {
                headerPillButton(
                    isActive: engine.openHeaderMenu == .model,
                    isDisabled: !engine.canToggleSettings,
                    helpText: "Switch local Ollama model"
                ) {
                    engine.toggleHeaderMenu(.model)
                } label: {
                    HStack(spacing: 5) {
                        Text(engine.selectedModel.isEmpty ? "Select model" : engine.selectedModel)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(engine.openHeaderMenu == .model ? .accentColor : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 125, alignment: .leading)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(engine.openHeaderMenu == .model ? .accentColor : .secondary)
                    }
                }
                .background(headerAnchorReader(for: .model))
            }

            headerPillButton(
                isActive: engine.panelMode == .pinned,
                isDisabled: false,
                helpText: engine.panelMode == .pinned
                    ? "Pinned mode — stays open for drag & drop (⌘⇧P)"
                    : "Panel mode — auto-hides on blur. Switch to Pinned for drag & drop (⌘⇧P)"
            ) {
                engine.togglePanelMode()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: engine.panelMode == .pinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(engine.panelMode == .pinned ? .accentColor : .secondary)
                    Text(engine.panelMode == .pinned ? "Pinned" : "Panel")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(engine.panelMode == .pinned ? .accentColor : .primary)
                        .lineLimit(1)
                }
            }

            headerPillButton(
                isActive: engine.isShowingSettings,
                isDisabled: !engine.canToggleSettings,
                helpText: engine.isShowingSettings
                    ? "Back to launcher (⌘, or Esc)"
                    : (hotKeyManager.isRegistered ? "Settings (⌘,)" : "Settings — shortcut conflict needs attention")
            ) {
                engine.toggleSettings(defaultTab: hotKeyManager.isRegistered ? .models : .hotkey)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: engine.isShowingSettings ? "chevron.left" : "gearshape")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(engine.isShowingSettings ? .accentColor : .secondary)
                    Text(engine.isShowingSettings ? "Back" : "Settings")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(engine.isShowingSettings ? .accentColor : .primary)
                        .lineLimit(1)
                    if engine.isShowingSettings {
                        Text("Esc")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                    } else if !hotKeyManager.isRegistered {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5, height: 5)
                    }
                }
            }
        }
    }
    private func headerAnchorReader(for menu: HeaderMenu) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: HeaderAnchorPreferenceKey.self,
                value: [menu: proxy.frame(in: .named(Self.coordinateSpaceName))]
            )
        }
    }

    private func headerPillButton<Label: View>(
        isActive: Bool,
        isDisabled: Bool,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 10)
                .frame(height: FlatDesign.pillHeight)
                .background(
                    isActive
                        ? Color.accentColor.opacity(0.14)
                        : Color.primary.opacity(0.075)
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isActive
                                ? Color.accentColor.opacity(0.45)
                                : Color.primary.opacity(0.10),
                            lineWidth: 1
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1.0)
        .help(helpText)
    }

    // MARK: - Floating Flat Dropdown Menus (v0.1.0 layout, opaque & shadowless)

    private var remainingContextPresets: [ContextAppItem] {
        engine.contextPresets.filter { preset in
            !engine.runningApps.contains(where: { $0.bundleID == preset.bundleID })
        }
    }

    private func floatingHeaderMenu(_ menu: HeaderMenu) -> some View {
        let anchor = headerMenuFrames[menu]
        let menuWidth = computedMenuWidth(for: menu)
        let topY = (anchor?.maxY ?? 34) + 6

        let rawX: CGFloat
        switch menu {
        case .context:
            rawX = anchor?.minX ?? 14
        case .model:
            rawX = anchor.map { $0.maxX - menuWidth } ?? (panelWidth - 14 - menuWidth)
        }
        let leadingX = min(max(rawX, 8), panelWidth - menuWidth - 8)

        return menuSurface(for: menu, width: menuWidth)
            // offset ではなく padding にすることで NSHostingController.sizeThatFits がメニュー高さを自動反映する
            .padding(.leading, leadingX)
            .padding(.top, topY)
    }

    private func computedMenuWidth(for menu: HeaderMenu) -> CGFloat {
        switch menu {
        case .context:
            return 236
        case .model:
            let longest = engine.availableModels.map(\.name.count).max() ?? 12
            if longest > 24 { return 264 }
            if longest > 16 { return 228 }
            return 196
        }
    }

    private func menuSurface(for menu: HeaderMenu, width: CGFloat) -> some View {
        let innerHeight: CGFloat
        let maxInnerHeight: CGFloat

        switch menu {
        case .context:
            let presets = remainingContextPresets
            var h: CGFloat = FlatDesign.menuRowHeight * 2
            if !engine.runningApps.isEmpty {
                h += FlatDesign.menuDividerHeight + FlatDesign.menuHeaderHeight
                h += CGFloat(engine.runningApps.count) * FlatDesign.menuRowHeight
            }
            if !presets.isEmpty {
                h += FlatDesign.menuDividerHeight + FlatDesign.menuHeaderHeight
                h += CGFloat(presets.count) * FlatDesign.menuRowHeight
            }
            innerHeight = h
            maxInnerHeight = FlatDesign.maxContextMenuInnerHeight

        case .model:
            innerHeight = CGFloat(engine.availableModels.count + 1) * FlatDesign.menuRowHeight
                + FlatDesign.menuDividerHeight
            maxInnerHeight = FlatDesign.maxModelMenuInnerHeight
        }

        let needsScroll = innerHeight > maxInnerHeight

        return Group {
            if needsScroll {
                ScrollView(.vertical, showsIndicators: true) {
                    menuRows(for: menu)
                }
                .frame(height: maxInnerHeight)
            } else {
                menuRows(for: menu)
            }
        }
        .padding(FlatDesign.menuPadding)
        .frame(width: width, alignment: .leading)
        .background(
            ZStack {
                Color(NSColor.windowBackgroundColor)
                Color.primary.opacity(0.04)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.menuRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.menuRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func menuRows(for menu: HeaderMenu) -> some View {
        switch menu {
        case .context:
            let autoTitle = engine.targetAppName.isEmpty
                ? "Auto"
                : "Auto (\(engine.targetAppName))"
            let presets = remainingContextPresets

            VStack(alignment: .leading, spacing: 0) {
                FlatMenuRow(
                    title: autoTitle,
                    isSelected: engine.manualAppContext == nil
                ) {
                    engine.selectAutoContext()
                    engine.closeHeaderMenu()
                    refocusPrompt()
                }

                FlatMenuRow(
                    title: "General (No App)",
                    isSelected: engine.manualAppContext == .general
                ) {
                    engine.selectGeneralContext()
                    engine.closeHeaderMenu()
                    refocusPrompt()
                }

                if !engine.runningApps.isEmpty {
                    flatMenuDivider
                    menuSectionHeader("Running Apps")
                    ForEach(engine.runningApps) { app in
                        FlatMenuRow(
                            title: app.name,
                            isSelected: isContextAppSelected(app)
                        ) {
                            engine.selectContextApp(app)
                            engine.closeHeaderMenu()
                            refocusPrompt()
                        }
                    }
                }

                if !presets.isEmpty {
                    flatMenuDivider
                    menuSectionHeader("Presets")
                    ForEach(presets) { preset in
                        FlatMenuRow(
                            title: preset.name,
                            isSelected: isContextAppSelected(preset)
                        ) {
                            engine.selectContextApp(preset)
                            engine.closeHeaderMenu()
                            refocusPrompt()
                        }
                    }
                }
            }

        case .model:
            VStack(alignment: .leading, spacing: 0) {
                ForEach(engine.availableModels) { model in
                    FlatMenuRow(
                        title: model.name,
                        isSelected: model.name == engine.selectedModel
                    ) {
                        engine.selectedModel = model.name
                        engine.closeHeaderMenu()
                        refocusPrompt()
                    }
                }
                flatMenuDivider
                FlatMenuRow(
                    title: "Manage Models…",
                    isSelected: false,
                    usesPlaceholderSlot: false
                ) {
                    engine.closeHeaderMenu()
                    engine.openSettings(tab: .models)
                }
            }
        }
    }

    private func isContextAppSelected(_ item: ContextAppItem) -> Bool {
        if case .app(let selected) = engine.manualAppContext {
            return selected.bundleID == item.bundleID
        }
        return false
    }

    private func menuSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .frame(height: FlatDesign.menuHeaderHeight, alignment: .leading)
    }

    private var flatMenuDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(height: 1)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }

    private var flatHairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(height: 1)
    }

    // MARK: - Input Bar (NSTextView with Blue Collapsed Path Tokens)

    private var canSend: Bool {
        !engine.shouldShowSetupCard &&
        !engine.selectedModel.isEmpty &&
        !engine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var inputPlaceholder: String {
        guard engine.isFileOpsMode else {
            return "Ask anything or type @ for files…"
        }
        return engine.selectedFileOperation?.syntaxHint
            ?? "copy / move / rename / trash / mkdir… (supports &&)"
    }

    private var primaryFileOpButtonTitle: String {
        engine.readyFileOperationPlan?.actionButtonTitle ?? "Run"
    }

    private var primaryFileOpButtonStyle: FlatActionButton.Style {
        guard let batch = engine.readyFileOperationPlan else { return .primary }
        return batch.hasDestructive ? .destructive : .primary
    }

    private var inputBar: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: engine.isFileOpsMode ? "folder" : "terminal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(engine.isFileOpsMode ? .accentColor : .accentColor.opacity(0.9))
                .frame(width: 18)

            PathTokenTextView(
                text: $engine.prompt,
                isFocused: $isPromptFocused,
                contentHeight: $engine.promptInputHeight,
                placeholder: inputPlaceholder,
                focusTrigger: engine.focusTrigger,
                collapseNonExistentPaths: engine.isFileOpsMode,
                undoResetTrigger: engine.promptUndoResetTrigger,
                minHeight: 20,
                maxHeight: 66,
                canAcceptFileDrop: {
                    !engine.isShowingSettings && !engine.isExecutingFileOperation && !engine.isFilePickerOpen
                },
                onFileDragStateChange: { isActive in
                    engine.updateFileDropTarget(isActive: isActive, source: .textView)
                },
                onDropFileURLs: { urls in
                    engine.handleDroppedFiles(urls)
                }
            ) { _ in
                if engine.openHeaderMenu != nil {
                    engine.closeHeaderMenu()
                }
                engine.updateFileSuggestions()
                if engine.isFileOpsMode {
                    engine.refreshFileOperationPlan()
                }
            }
            .frame(height: engine.promptInputHeight)
            
            if !engine.prompt.isEmpty {
                Button {
                    engine.clearPrompt()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Clear prompt")
            }

            Button {
                engine.openFilePicker()
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(engine.isExecutingFileOperation || engine.isFilePickerOpen)
            .help("Insert files or folders (⌘O)")

            Button {
                engine.importFinderSelection()
            } label: {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(engine.isExecutingFileOperation || engine.isImportingFinderSelection)
            .help("Import Finder selection (⌘⇧F)")
            
            if !engine.isFileOpsMode {
                Button {
                    engine.analyzeClipboardLog()
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(engine.shouldShowSetupCard || engine.selectedModel.isEmpty || engine.isLoading || engine.isExecutingFileOperation)
                .help("Analyze log from clipboard locally (⌘⇧L)")
                
                Button {
                    engine.enableThinking.toggle()
                } label: {
                    Text("Think")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            engine.enableThinking
                                ? Color.accentColor.opacity(0.14)
                                : Color.primary.opacity(0.06)
                        )
                        .foregroundColor(engine.enableThinking ? .accentColor : .secondary)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    engine.enableThinking
                                        ? Color.accentColor.opacity(0.45)
                                        : Color.primary.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(engine.enableThinking
                    ? "Thinking mode ON (slower, deeper reasoning)"
                    : "Thinking mode OFF (faster responses)")
            }

            if engine.isFileOpsMode {
                FlatActionButton(
                    title: primaryFileOpButtonTitle,
                    style: primaryFileOpButtonStyle,
                    isDisabled: !engine.canRunCurrentFileOperation
                ) {
                    engine.executeCurrentFileOperation()
                    refocusPrompt()
                }
            } else if engine.isLoading {
                FlatActionButton(title: "Stop", style: .secondary) {
                    engine.cancelRequest(showCancelledMessage: true)
                    refocusPrompt()
                }
            } else {
                FlatActionButton(title: "Send", style: .primary, isDisabled: !canSend) {
                    engine.sendToOllama()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(NSColor.textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.inputRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.inputRadius, style: .continuous)
                .strokeBorder(
                    isPromptFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12),
                    lineWidth: 1
                )
        )
    }

    // MARK: - File Suggestions (v0.1.0 Individual Flat Rounded Rows)

    private var fileSuggestionsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Files & Folders (click to insert)")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)

            if engine.fileSuggestions.isEmpty {
                HStack {
                    Text("No matching files found")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Dismiss") {
                        engine.clearFileSuggestions()
                        refocusPrompt()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.10))
                    .clipShape(Capsule())
                    .contentShape(Capsule())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
            } else {
                let displayCount = min(engine.fileSuggestions.count, LauncherEngine.maxFileSuggestions)
                ForEach(0..<displayCount, id: \.self) { index in
                    fileSuggestionRow(engine.fileSuggestions[index], index: index)
                }
            }
        }
    }

    private func fileSuggestionRow(_ entry: FileEntry, index: Int) -> some View {
        let isSelected = index == engine.selectedFileIndex
        let parentLabel = entry.isShortcut ? "" : abbreviatedParentPath(for: entry.url)

        return HStack(spacing: 2) {
            Button {
                engine.insertFilePath(entry.url, isDirectory: entry.isDirectory)
                refocusPrompt()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: entry.isDirectory ? "folder" : "doc.text")
                        .font(.system(size: 12))
                        .foregroundColor(entry.isDirectory || isSelected ? .accentColor : .secondary)
                        .frame(width: 16)
                    Text(entry.isDirectory && !entry.isShortcut ? entry.name + "/" : entry.name)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    if !parentLabel.isEmpty {
                        Text(parentLabel)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    // Color.clear を使わず opacity 切替にすることで縦爆伸びと横揺れの両方を防ぐ
                    Text(engine.hasNavigatedFileSuggestions ? "Tab / ↩" : "Tab")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .opacity(isSelected ? 1 : 0)
                        .frame(width: 52, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if entry.isDirectory {
                Button {
                    engine.browseFolder(entry.url)
                    refocusPrompt()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isSelected ? .accentColor : .secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Browse inside \(entry.name)/ (→)")
            }
        }
        .background(
            isSelected
                ? Color.accentColor.opacity(0.14)
                : Color.primary.opacity(0.04)
        )
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor.opacity(0.45)
                        : Color.primary.opacity(0.09),
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            if hovering {
                engine.setSelectedFileIndex(index)
            }
        }
    }

    // MARK: - Quick Actions & Common Phrases (v0.1.0 2-section layout)

    private var quickActionsSections: some View {
        let primaryChips = engine.quickChips.filter(\.isPrimary)
        let commonChips = engine.quickChips.filter { !$0.isPrimary }

        return VStack(alignment: .leading, spacing: 8) {
            if !primaryChips.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Quick Actions · \(engine.contextDisplayName)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.leading, 2)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(primaryChips) { chip in
                                SolidChipButton(title: chip.title, isAccent: true) {
                                    engine.applyQuickChip(chip)
                                    refocusPrompt()
                                }
                            }
                        }
                    }
                }
            }

            if !commonChips.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Common Phrases")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .padding(.leading, 2)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(commonChips) { chip in
                                SolidChipButton(title: chip.title, isAccent: false) {
                                    engine.applyQuickChip(chip)
                                    refocusPrompt()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - File Operations Chips & Card (Tier 1 + Batch + &&)

    private var shouldShowFileOpsCard: Bool {
        if engine.isExecutingFileOperation || engine.fileOperationResult != nil || engine.lastFileUndoBatch != nil {
            return true
        }
        if case .idle = engine.fileOperationPlan {
            return false
        }
        return true
    }

    private var fileOpsChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(FileOperationKind.allCases) { op in
                    let isSelected = engine.selectedFileOperation == op
                    let isDestructive = op.isDestructive
                    Button {
                        engine.applyFileOperationChip(op)
                        refocusPrompt()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: op.systemImage)
                                .font(.system(size: 10, weight: .semibold))
                            Text(op.title)
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSelected
                                ? (isDestructive ? Color.red.opacity(0.14) : Color.accentColor.opacity(0.14))
                                : Color.primary.opacity(0.06)
                        )
                        .foregroundColor(
                            isSelected
                                ? (isDestructive ? .red : .accentColor)
                                : (isDestructive ? .red.opacity(0.9) : .primary)
                        )
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected
                                        ? (isDestructive ? Color.red.opacity(0.42) : Color.accentColor.opacity(0.45))
                                        : Color.primary.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(op.syntaxHint)
                }
                    
                let isChainDisabled = engine.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    engine.appendChainSeparator()
                    refocusPrompt()
                } label: {
                    Text("&&")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06))
                        .foregroundColor(isChainDisabled ? Color.primary.opacity(0.45) : .secondary)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isChainDisabled)
                .help("Chain another command (&&)")
            }
        }
    }

    private var fileOpsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.isExecutingFileOperation {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Running file operation…")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
            } else if let result = engine.fileOperationResult {
                fileOpsResultContent(result)
            } else {
                switch engine.fileOperationPlan {
                case .idle:
                    EmptyView()
                case .incomplete(let op, let message, let showInsertTo):
                    HStack(spacing: 8) {
                        badgeLabel(
                            text: op?.badgeText ?? "&&",
                            tint: (op?.isDestructive ?? false) ? .red : .accentColor
                        )
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        if showInsertTo {
                            SolidChipButton(title: "+ to @", isAccent: true) {
                                engine.appendToDestinationToken()
                                refocusPrompt()
                            }
                        }
                    }
                case .invalid(let op, let message):
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundColor(.orange)
                        Text(op.map { "\($0.title): \(message)" } ?? message)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                case .moveMultipleDestinations(let segmentIndex, let message):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Text(message)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                        HStack(spacing: 8) {
                            FlatActionButton(title: "Switch to Copy", style: .primary) {
                                engine.switchMoveToCopy(atSegmentIndex: segmentIndex)
                                refocusPrompt()
                            }
                        }
                    }
                case .blocked(let message, let trashURLs, let segmentIndex):
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.orange)
                        HStack(spacing: 8) {
                            if !trashURLs.isEmpty {
                                FlatActionButton(
                                    title: trashURLs.count == 1 ? "Use Trash Instead" : "Trash \(trashURLs.count) Items Instead",
                                    style: .destructive
                                ) {
                                    engine.useTrashInstead(for: trashURLs, atSegmentIndex: segmentIndex)
                                    refocusPrompt()
                                }
                            }
                            FlatActionButton(title: "Ask AI", style: .secondary) {
                                engine.exitFileOpsModeAndAskAI()
                            }
                        }
                    }
                case .unrecognized:
                    HStack(spacing: 8) {
                        Text("Not a Tier 1 file command (pick a chip above or ask AI).")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        FlatActionButton(title: "Ask AI", style: .secondary) {
                            engine.exitFileOpsModeAndAskAI()
                        }
                    }
                case .ready(let batch):
                    fileOpsReadyContent(batch)
                }
            }

            if !engine.isExecutingFileOperation,
               engine.fileOperationResult == nil,
               let undoBatch = engine.lastFileUndoBatch {
                if case .idle = engine.fileOperationPlan {
                    fileOpsUndoBar(undoBatch)
                } else {
                    flatHairline
                    fileOpsUndoBar(undoBatch)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    private func badgeLabel(text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14))
            .clipShape(Capsule())
    }

    private func fileOpsReadyContent(_ batch: FileOperationBatchPlan) -> some View {
        let previewLimit = 6
        let visibleActions = Array(batch.actions.prefix(previewLimit))
        let overflowCount = max(0, batch.actions.count - previewLimit)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                badgeLabel(
                    text: batch.badgeText,
                    tint: batch.hasDestructive ? .red : .accentColor
                )

                if batch.actions.count == 1, let single = batch.actions.first {
                    Text(single.displayLine)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            if batch.actions.count > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(visibleActions.enumerated()), id: \.element.id) { idx, action in
                        HStack(spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 18, alignment: .trailing)
                            Text(action.operation.badgeText)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(action.operation.isDestructive ? .red : .accentColor)
                            Text(action.displayLine)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if action.hasConflict {
                                Text("KEEP BOTH")
                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                    if overflowCount > 0 {
                        Text("… and \(overflowCount) more action(s)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(.leading, 24)
                    }
                }
            }

            if !batch.warningNotes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(batch.warningNotes.prefix(3), id: \.self) { note in
                        Text(note)
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                    if batch.warningNotes.count > 3 {
                        Text("… and \(batch.warningNotes.count - 3) more warning(s)")
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                }
            }

            HStack(spacing: 8) {
                Text(batch.shellCommand)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                copyFileCommandButton
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(NSColor.textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
            )

            HStack(spacing: 8) {
                Spacer()
                if batch.hasDestructive {
                    FlatActionButton(title: "\(batch.actionButtonTitle) ⌘↩", style: .destructive) {
                        engine.executeCurrentFileOperation()
                        refocusPrompt()
                    }
                } else if batch.hasConflict {
                    FlatActionButton(title: "\(batch.actionButtonTitle) ⌘↩", style: .primary) {
                        engine.executeCurrentFileOperation()
                        refocusPrompt()
                    }
                } else {
                    FlatActionButton(title: "\(batch.actionButtonTitle) ↩", style: .primary) {
                        engine.executeCurrentFileOperation()
                        refocusPrompt()
                    }
                }
            }
        }
    }

    private func fileOpsResultContent(_ result: FileOperationResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(result.isSuccess ? .accentColor : .orange)
                Text(result.summary)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(result.isSuccess ? .primary : .orange)
                    .lineLimit(2)
                Spacer()

                if result.undoBatch != nil, engine.lastFileUndoBatch != nil {
                    FlatActionButton(title: "Undo", style: .secondary) {
                        engine.undoLastFileOperation()
                        refocusPrompt()
                    }
                }

                if result.shellCommand != nil {
                    copyFileCommandButton
                }

                Button {
                    engine.clearFileOperationResult()
                    refocusPrompt()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            if let detail = result.detail, !detail.isEmpty {
                ScrollView {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(10)
                .background(Color(NSColor.textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
            }
        }
    }

    private func fileOpsUndoBar(_ batch: FileOperationBatchUndo) -> some View {
        HStack(spacing: 8) {
            Text("Last: \(batch.label)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            FlatActionButton(title: "Undo", style: .secondary) {
                engine.undoLastFileOperation()
                refocusPrompt()
            }
        }
    }

    private var copyFileCommandButton: some View {
        Button {
            engine.copyCurrentFileCommand()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: engine.isFileCommandCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .bold))
                Text(engine.isFileCommandCopied ? "Copied" : "Copy Cmd")
                    .font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                engine.isFileCommandCopied
                    ? Color.accentColor.opacity(0.14)
                    : Color.primary.opacity(0.07)
            )
            .foregroundColor(engine.isFileCommandCopied ? .accentColor : .primary)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        engine.isFileCommandCopied
                            ? Color.accentColor.opacity(0.45)
                            : Color.primary.opacity(0.10),
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Copy shell command (⌘⇧C)")
    }

    // MARK: - Response Area (AI Mode)

    private var responseCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !engine.statusText.isEmpty || engine.isLoading || !engine.responseText.isEmpty {
                HStack(spacing: 6) {
                    if engine.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    if !engine.statusText.isEmpty {
                        Text(engine.statusText)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if !engine.responseText.isEmpty {
                        Button {
                            engine.copyResponse()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: engine.isResponseCopied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10, weight: .bold))
                                Text(engine.isResponseCopied ? "Copied" : "Copy ⌘⇧C")
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                engine.isResponseCopied
                                    ? Color.accentColor.opacity(0.14)
                                    : Color.primary.opacity(0.07)
                            )
                            .foregroundColor(engine.isResponseCopied ? .accentColor : .primary)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        engine.isResponseCopied
                                            ? Color.accentColor.opacity(0.45)
                                            : Color.primary.opacity(0.10),
                                        lineWidth: 1
                                    )
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Copy full response (⌘⇧C)")
                    }
                }
            }

            if !engine.responseText.isEmpty {
                ScrollView {
                    Text(engine.responseText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: estimatedResponseHeight)
                .background(Color(NSColor.textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                )
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    private var estimatedResponseHeight: CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let text = engine.responseText.hasSuffix("\n")
            ? engine.responseText + " "
            : engine.responseText
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: 608, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let contentHeight = ceil(rect.height) + 30
        return min(max(contentHeight, 40), 280)
    }

    // MARK: - Footer Hints

    private var footerHintBar: some View {
        HStack(spacing: 8) {
            if let notice = engine.footerNotice {
                Text(notice.message)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(notice.isError ? .orange : .accentColor)
                    .lineLimit(1)
            } else {
                Text(footerShortcutHint)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(hotKeyManager.isRegistered ? hotKeyManager.currentShortcut.displayString : "Shortcut conflict")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(hotKeyManager.isRegistered ? .secondary : .orange)
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
    }

    private var footerShortcutHint: String {
        let escHint = engine.panelMode == .pinned ? "Esc Unpin" : "Esc Close"
        if engine.openHeaderMenu != nil {
            return "Esc Close menu"
        }
        if engine.isShowingFileQuery {
            return "↑↓ Move · Tab Insert · → Browse · Esc Dismiss"
        }
        if engine.isFileOpsMode {
            if let ready = engine.readyFileOperationPlan {
                if ready.requiresCommandConfirm {
                    return "⌘↩ Confirm · ⌘⇧C Copy Cmd · \(escHint)"
                }
                return "↩ Run · ⌘⇧C Copy Cmd · \(escHint)"
            }
            return "⌘O Browse · ⌘⇧F Finder · && Chain · \(escHint)"
        }
        if engine.isLoading {
            return "Esc Stop · ⌘, Settings"
        }
        if engine.panelMode == .pinned {
            return "Drop files here · ⌘O Browse · ⌘⇧F Finder · ⌘⇧L Log · Esc Unpin"
        }
        return "↩ Send · ⌘O Browse · ⌘⇧F Finder · ⌘⇧L Log · ⌘⇧P Pin · \(escHint)"
    }

    // MARK: - Helpers

    private func refocusPrompt() {
        isPromptFocused = true
        engine.focusTrigger += 1
    }

    private func abbreviatedParentPath(for url: URL) -> String {
        if url.path == "/" { return "" }
        let parent = url.deletingLastPathComponent().path
        let home = NSHomeDirectory()
        if parent == home { return "~" }
        if parent.hasPrefix(home + "/") {
            return "~" + parent.dropFirst(home.count)
        }
        return parent
    }
}

// MARK: - Flat Menu Row (Monterey-style rounded accent hover, no panel resize)

private struct FlatMenuRow: View {
    let title: String
    let isSelected: Bool
    var usesPlaceholderSlot: Bool = true
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if usesPlaceholderSlot {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isHovered ? .white : .primary)
                        .frame(width: 14)
                        .opacity(isSelected ? 1 : 0)
                } else {
                    Spacer()
                        .frame(width: 14)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(isHovered ? .white : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 8)
            .frame(height: FlatDesign.menuRowHeight)
            .background(isHovered ? Color.accentColor : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: FlatDesign.menuItemRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: FlatDesign.menuItemRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Unified In-Panel Settings Card (Big Sur / Monterey Flat Rounded)

private struct UnifiedSettingsCard: View {
    @ObservedObject var engine: LauncherEngine
    @ObservedObject var hotKeyManager: HotKeyManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                // Big Sur / Monterey segmented capsule track
                HStack(spacing: 2) {
                    ForEach(SettingsTab.allCases) { tab in
                        tabButton(tab)
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                Spacer()
            }
            Rectangle()
                .fill(Color.primary.opacity(0.09))
                .frame(height: 1)

            switch engine.selectedSettingsTab {
            case .models:
                OllamaSetupCard(engine: engine, showsOuterCard: false)
            case .hotkey:
                HotKeySettingsContent(manager: hotKeyManager)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }

    private func tabButton(_ tab: SettingsTab) -> some View {
        let isSelected = engine.selectedSettingsTab == tab
        let hasWarning = (tab == .hotkey && !hotKeyManager.isRegistered)

        return Button {
            engine.selectedSettingsTab = tab
            if tab == .models {
                Task { await engine.refreshModels() }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(tab.title)
                    .font(.caption.weight(.semibold))
                if hasWarning {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(isSelected ? Color(NSColor.windowBackgroundColor) : Color.clear)
            .foregroundColor(isSelected ? .primary : .secondary)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.primary.opacity(0.12) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Ollama Setup & Model Manager Card

private struct OllamaSetupCard: View {
    @ObservedObject var engine: LauncherEngine
    var showsOuterCard: Bool = true
    @State private var modelPendingDeletion: OllamaModelInfo? = nil
    private static let modelRowHeight: CGFloat = 36
    private static let modelRowSpacing: CGFloat = 6
    private static let maxModelListHeight: CGFloat = 176

    private var isPulling: Bool {
        if case .pulling = engine.setupState { return true }
        return false
    }

    private var isBusyWithModels: Bool {
        isPulling || engine.deletingModel != nil
    }

    var body: some View {
        Group {
            if showsOuterCard {
                cardContent
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FlatDesign.cardRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                    )
            } else {
                cardContent
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .confirmationDialog(
            "Delete \"\(modelPendingDeletion?.name ?? "")\"?",
            isPresented: Binding(
                get: { modelPendingDeletion != nil },
                set: { if !$0 { modelPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Model", role: .destructive) {
                if let target = modelPendingDeletion {
                    engine.deleteModel(target.name)
                }
                modelPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                modelPendingDeletion = nil
            }
        } message: {
            if let target = modelPendingDeletion {
                Text("This will remove \(target.name) (\(engine.formatModelSize(target.size))) from Ollama on your Mac.")
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsOuterCard {
                Text("Ollama Setup")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
            }

            switch engine.setupState {
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking local Ollama…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

            case .notInstalled:
                Text("Ollama is not installed on this Mac yet. Flintlet can install it automatically.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    FlatActionButton(title: "Install Ollama", style: .primary) {
                        engine.installOllama()
                    }
                    FlatActionButton(title: "Recheck", style: .secondary) {
                        Task { await engine.checkAndStartOllama() }
                    }
                }

            case .installing(let log):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(log)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

            case .needsAdminLink:
                let cmd = "sudo ln -s /Applications/Ollama.app/Contents/Resources/ollama /usr/local/bin/ollama"
                Text("Optional: add the ollama command to /usr/local/bin for Terminal usage (requires admin password).")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(cmd)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FlatDesign.codeRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                    )
                HStack(spacing: 8) {
                    FlatActionButton(title: "Copy Command", style: .primary) {
                        engine.copyToClipboard(cmd)
                    }
                    FlatActionButton(title: "Continue", style: .secondary) {
                        engine.retryAfterAdminLink()
                    }
                }

            case .notRunning:
                Text("Ollama is installed but not currently running.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    FlatActionButton(title: "Start Ollama", style: .primary) {
                        Task { await engine.startOllama() }
                    }
                    FlatActionButton(title: "Recheck", style: .secondary) {
                        Task { await engine.checkAndStartOllama() }
                    }
                }

            case .noModels:
                Text("No local models found. Install the recommended starter model or pick another.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                FlatActionButton(title: "Install Recommended (\(engine.defaultModelTag))", style: .primary) {
                    engine.pullModel(engine.defaultModelTag)
                }
                pullControlsSection

            case .pulling(let model, let status, let progress):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Pulling \(model)")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    ProgressView(value: progress > 0 ? progress : nil)
                        .progressViewStyle(.linear)
                    Text(status)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

            case .ready:
                installedModelsSection
                Rectangle()
                    .fill(Color.primary.opacity(0.09))
                    .frame(height: 1)
                pullControlsSection

            case .error(let message):
                Text(message)
                    .font(.caption)
                    .foregroundColor(.orange)
                HStack(spacing: 8) {
                    FlatActionButton(title: "Retry", style: .primary) {
                        Task { await engine.checkAndStartOllama() }
                    }
                    if !engine.availableModels.isEmpty {
                        FlatActionButton(title: "Back to Models", style: .secondary) {
                            engine.dismissSetupIfModelsAvailable()
                        }
                    }
                }
            }

            if !engine.modelActionStatus.isEmpty {
                Text(engine.modelActionStatus)
                    .font(.caption2)
                    .foregroundColor(engine.modelActionIsError ? .orange : .secondary)
            }
        }
    }

    private var installedModelsSection: some View {
        let count = engine.availableModels.count
        let contentHeight = CGFloat(count) * Self.modelRowHeight
            + CGFloat(max(0, count - 1)) * Self.modelRowSpacing
        let needsScroll = contentHeight > Self.maxModelListHeight

        let rows = VStack(spacing: Self.modelRowSpacing) {
            ForEach(engine.availableModels) { model in
                installedModelRow(model)
            }
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Installed Models (\(engine.availableModels.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    Task { await engine.refreshModels() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .bold))
                        Text("Refresh")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithModels)
            }
            
            if needsScroll {
                ScrollView(.vertical, showsIndicators: true) {
                    rows
                }
                .frame(height: Self.maxModelListHeight)
            } else {
                rows
            }
        }
    }
    
    private func installedModelRow(_ model: OllamaModelInfo) -> some View {
        let isActive = model.name == engine.selectedModel
        let isDeletingThis = engine.deletingModel == model.name

        return HStack(spacing: 8) {
            Button {
                engine.selectedModel = model.name
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundColor(isActive ? .accentColor : .secondary)
                    Text(model.name)
                        .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(engine.formatModelSize(model.size))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.secondary)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusyWithModels)

            if isDeletingThis {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 24, height: 24)
            } else {
                Button {
                    modelPendingDeletion = model
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithModels)
                .help("Delete \(model.name) from Ollama")
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 6)
        .frame(height: Self.modelRowHeight)
        .background(
            isActive
                ? Color.accentColor.opacity(0.11)
                : Color(NSColor.textBackgroundColor)
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    isActive ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.09),
                    lineWidth: 1
                )
        )
    }

    private var pullControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            hardwareProfileBanner
            
            recommendedModelsSection
            
            VStack(alignment: .leading, spacing: 6) {
                Text("All Quick Pull Models")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                
                ChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(engine.quickPullEvaluations) { evaluation in
                        quickPullChip(for: evaluation)
                    }
                }
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("Pull Custom Model Tag")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                
                HStack(spacing: 6) {
                    TextField("", text: $engine.customModelTag)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .background(Color(NSColor.textBackgroundColor))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
                        )
                        .accessibilityLabel("Custom model tag")
                        .onSubmit { engine.pullCustomModel() }
                    
                    FlatActionButton(
                        title: "Pull",
                        style: .primary,
                        isDisabled: isBusyWithModels || engine.customModelTag.trimmingCharacters(in: .whitespaces).isEmpty
                    ) {
                        engine.pullCustomModel()
                    }
                }
            }
        }
    }

    private var hardwareProfileBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: engine.hardwareProfile.formFactor.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 14)
                .help(engine.hardwareProfile.formFactor.displayName)
            Text(engine.hardwareProfile.summaryTitle)
                .font(.caption2.weight(.medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(engine.hardwareProfile.budgetHint)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundColor(.accentColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var recommendedModelsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recommended for This Mac")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            
            HStack(spacing: 6) {
                ForEach(engine.modelRecommendations.slots) { slot in
                    recommendedModelButton(slot: slot)
                }
            }
            
            if engine.hardwareProfile.hasHeadroomBeyondCatalog {
                let comfort = MacHardwareProfile.formatDecimalGB(engine.hardwareProfile.comfortBudgetBytes)
                Text("Headroom for larger custom tags (comfortably up to ~\(comfort)).")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func recommendedModelButton(slot: ModelRecommendations.Slot) -> some View {
        let evaluation = slot.evaluation
        let installed = engine.installedModel(matching: evaluation.spec.tag)
        let isInstalled = installed != nil
        let isActive = installed?.name == engine.selectedModel
        let isPrimaryCTA = slot.id == "standard" && !isInstalled
        let badgeColor = fitBadgeColor(for: evaluation.fit)
        
        return Button {
            if let installed {
                engine.selectedModel = installed.name
            } else {
                engine.pullModel(evaluation.spec.tag)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(slot.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isPrimaryCTA || isActive ? .accentColor : .secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(evaluation.formattedSize)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(.secondary)
                }
                
                HStack(spacing: 4) {
                    if isInstalled {
                        Image(systemName: isActive ? "checkmark.circle.fill" : "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(isActive ? .accentColor : .secondary)
                    }
                    Text(evaluation.spec.tag)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isPrimaryCTA ? .accentColor : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let badge = evaluation.fit.compactBadgeText, !isInstalled {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(badgeColor)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isPrimaryCTA || isActive
                ? Color.accentColor.opacity(0.11)
                : Color(NSColor.textBackgroundColor)
            )
            .clipShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous)
                    .strokeBorder(
                        isPrimaryCTA || isActive
                        ? Color.accentColor.opacity(0.42)
                        : Color.primary.opacity(0.10),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: FlatDesign.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusyWithModels)
        .opacity(isBusyWithModels ? 0.55 : 1.0)
        .help(evaluation.tooltip(isAppleSilicon: engine.hardwareProfile.isAppleSilicon))
    }

    private func quickPullChip(for evaluation: QuickPullEvaluation) -> some View {
        let installed = engine.installedModel(matching: evaluation.spec.tag)
        let isInstalled = installed != nil
        let isActive = installed?.name == engine.selectedModel
        let isAccent = isActive || (!isInstalled && evaluation.spec.tag == engine.defaultModelTag)
        let badgeColor = fitBadgeColor(for: evaluation.fit)
        
        return Button {
            if let installed {
                engine.selectedModel = installed.name
            } else {
                engine.pullModel(evaluation.spec.tag)
            }
        } label: {
            HStack(spacing: 4) {
                if isInstalled {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(isAccent ? .accentColor : .secondary)
                }
                Text(evaluation.spec.tag)
                    .font(.system(size: 11, weight: isAccent || isInstalled ? .semibold : .medium))
                    .foregroundColor(isAccent ? .accentColor : (evaluation.fit == .tooLarge && !isInstalled ? .primary.opacity(0.75) : .primary))
                Text(evaluation.formattedSize)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(.secondary)
                if !isInstalled, let badge = evaluation.fit.compactBadgeText {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(badgeColor)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: FlatDesign.pillHeight)
            .background(
                isAccent
                ? Color.accentColor.opacity(0.12)
                : Color.primary.opacity(0.06)
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isAccent
                        ? Color.accentColor.opacity(0.40)
                        : Color.primary.opacity(0.10),
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isBusyWithModels)
        .opacity(isBusyWithModels ? 0.55 : 1.0)
        .help(evaluation.tooltip(isAppleSilicon: engine.hardwareProfile.isAppleSilicon))
    }

    private func fitBadgeColor(for fit: ModelFitTier) -> Color {
        switch fit {
        case .comfortable: return .accentColor
        case .tight, .slowCPU: return .orange
        case .tooLarge: return .red.opacity(0.85)
        }
    }
}

// MARK: - Reusable Controls (Flat Capsules)

struct FlatActionButton: View {
    enum Style {
        case primary
        case secondary
        case destructive
    }

    let title: String
    let style: Style
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .frame(height: 26)
                .background(backgroundColor)
                .foregroundColor(foregroundColor)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
    }

    private var backgroundColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.08)
        }
        switch style {
        case .primary: return Color.accentColor
        case .secondary: return Color.primary.opacity(0.08)
        case .destructive: return Color.red.opacity(0.13)
        }
    }

    private var foregroundColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.55)
        }
        switch style {
        case .primary: return Color.white
        case .secondary: return Color.primary
        case .destructive: return Color.red
        }
    }

    private var borderColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.12)
        }
        switch style {
        case .primary: return Color.clear
        case .secondary: return Color.primary.opacity(0.11)
        case .destructive: return Color.red.opacity(0.35)
        }
    }
}
struct SolidChipButton: View {
    let title: String
    let isAccent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    isAccent
                        ? Color.accentColor.opacity(0.12)
                        : Color.primary.opacity(0.06)
                )
                .foregroundColor(isAccent ? .accentColor : .primary)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isAccent
                                ? Color.accentColor.opacity(0.40)
                                : Color.primary.opacity(0.10),
                            lineWidth: 1
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                totalHeight += rowHeight + verticalSpacing
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        if !subviews.isEmpty {
            totalHeight += rowHeight
            maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
        }

        let resolvedWidth = maxWidth.isFinite ? maxWidth : maxRowWidth
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > bounds.width {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + currentX, y: bounds.minY + currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
