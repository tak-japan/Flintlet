import AppKit
import SwiftUI

@MainActor
enum FileDropHelper {
    static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        var seen = Set<String>()
        var results: [URL] = []
        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let resolved = (rawURL as NSURL).filePathURL ?? rawURL
            let standardized = resolved.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path) else { continue }
            if seen.insert(standardized.path).inserted {
                results.append(standardized)
            }
        }
        return results
    }

    static func hasFileURLs(in pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }
}

final class PathTokenAttachment: NSTextAttachment {
    let rawText: String
    let displayText: String
    let tooltipText: String

    init(rawText: String, displayText: String, tooltipText: String, font: NSFont) {
        self.rawText = rawText
        self.displayText = displayText
        self.tooltipText = tooltipText
        super.init(data: nil, ofType: nil)
        self.attachmentCell = PathTokenAttachmentCell(displayText: displayText, font: font)
    }

    required init?(coder: NSCoder) {
        self.rawText = ""
        self.displayText = ""
        self.tooltipText = ""
        super.init(coder: coder)
    }
}

final class PathTokenAttachmentCell: NSTextAttachmentCell {
    private static let horizontalPadding: CGFloat = 2
    private static let maxTextWidth: CGFloat = 260

    private let displayText: String
    private let tokenFont: NSFont
    private nonisolated let cachedCellSize: NSSize
    private nonisolated let cachedBaselineOffset: NSPoint

    private static let truncatingParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()

    init(displayText: String, font: NSFont) {
        self.displayText = displayText
        self.tokenFont = font
        self.cachedCellSize = Self.measureCellSize(displayText: displayText, font: font)
        self.cachedBaselineOffset = NSPoint(x: 0, y: font.descender)
        super.init(textCell: displayText)
    }

    required init(coder: NSCoder) {
        let defaultFont = NSFont.systemFont(ofSize: 14, weight: .medium)
        self.displayText = ""
        self.tokenFont = defaultFont
        self.cachedCellSize = Self.measureCellSize(displayText: "", font: defaultFont)
        self.cachedBaselineOffset = NSPoint(x: 0, y: defaultFont.descender)
        super.init(coder: coder)
    }

    private static func measureCellSize(displayText: String, font: NSFont) -> NSSize {
        let measured = (displayText as NSString).size(withAttributes: [.font: font])
        let width = min(ceil(measured.width), maxTextWidth) + horizontalPadding * 2
        let height = ceil(font.ascender - font.descender)
        return NSSize(width: width, height: height)
    }

    private var drawAttributes: [NSAttributedString.Key: Any] {
        [
            .font: tokenFont,
            .foregroundColor: NSColor.systemBlue,
            .paragraphStyle: Self.truncatingParagraphStyle
        ]
    }

    nonisolated override func cellSize() -> NSSize {
        cachedCellSize
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        cachedBaselineOffset
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let textRect = cellFrame.insetBy(dx: Self.horizontalPadding, dy: 0)
        let measured = (displayText as NSString).size(withAttributes: [.font: tokenFont])
        let yOffset = max(0, (textRect.height - measured.height) / 2)
        let drawRect = NSRect(
            x: textRect.origin.x,
            y: textRect.origin.y + yOffset,
            width: textRect.width,
            height: min(textRect.height, ceil(measured.height))
        )
        (displayText as NSString).draw(in: drawRect, withAttributes: drawAttributes)
    }

    override func wantsToTrackMouse() -> Bool {
        false
    }
}

final class TokenPromptTextView: NSTextView {

    var placeholder: String = "" {
        didSet {
            if oldValue != placeholder {
                needsDisplay = true
            }
        }
    }

    var onExpandTokenAttachment: ((PathTokenAttachment) -> Void)?
    var onWillMouseDown: ((Bool) -> Void)?
    var onLayoutMetricsChanged: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private var windowObservers: [NSObjectProtocol] = []
    private var hoveredAttachment: PathTokenAttachment?
    private var tooltipShowTask: Task<Void, Never>?
    private var tooltipPanel: NSPanel?
    private var tooltipBox: NSView?
    private var tooltipTintView: NSView?
    private var tooltipLabel: NSTextField?

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard string.isEmpty, !placeholder.isEmpty, !hasMarkedText() else { return }
        let drawFont = font ?? NSFont.systemFont(ofSize: 14)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: drawFont,
            .foregroundColor: NSColor.placeholderTextColor
        ]
        let padding = textContainer?.lineFragmentPadding ?? 0
        let point = NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y)
        (placeholder as NSString).draw(at: point, withAttributes: attrs)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeWindowObservers()
            hideTooltip()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        hideTooltip()
        guard let window else { return }

        let nc = NotificationCenter.default
        let resign = nc.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideTooltip()
            }
        }
        let move = nc.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideTooltip()
            }
        }
        windowObservers = [resign, move]
    }

    override func resignFirstResponder() -> Bool {
        hideTooltip()
        return super.resignFirstResponder()
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        hideTooltip()
        onLayoutMetricsChanged?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        hideTooltip()
        onLayoutMetricsChanged?()
    }

    override func copy(_ sender: Any?) {
        guard let serialized = serializedSelectedString(), !serialized.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(serialized, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard let serialized = serializedSelectedString(), !serialized.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(serialized, forType: .string)
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)

        guard let hit = pathTokenHit(at: event.locationInWindow) else {
            hideTooltip()
            return
        }
        if hoveredAttachment === hit.attachment {
            return
        }

        hideTooltip()
        let target = hit.attachment
        hoveredAttachment = target
        tooltipShowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.hoveredAttachment === target,
                  self.window?.isVisible == true else { return }
            self.showTooltip(for: target)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hideTooltip()
    }

    override func mouseDown(with event: NSEvent) {
        hideTooltip()
        if event.clickCount == 2,
           let hit = pathTokenHit(at: event.locationInWindow) {
            onExpandTokenAttachment?(hit.attachment)
            return
        }
        if event.clickCount == 1 {
            let isTokenHit = pathTokenHit(at: event.locationInWindow) != nil
            onWillMouseDown?(isTokenHit)
        }
        super.mouseDown(with: event)
    }

    func index(of target: PathTokenAttachment) -> Int? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, stop in
            if let attachment = value as? PathTokenAttachment, attachment === target {
                found = range.location
                stop.pointee = true
            }
        }
        return found
    }

    func hideTooltip() {
        tooltipShowTask?.cancel()
        tooltipShowTask = nil
        hoveredAttachment = nil
        tooltipPanel?.orderOut(nil)
    }

    private func removeWindowObservers() {
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    private func pathTokenHit(at windowPoint: NSPoint) -> (charIndex: Int, attachment: PathTokenAttachment)? {
        guard let lm = layoutManager,
              let tc = textContainer,
              let storage = textStorage,
              storage.length > 0 else { return nil }
        let localPoint = convert(windowPoint, from: nil)
        let containerPoint = NSPoint(
            x: localPoint.x - textContainerOrigin.x,
            y: localPoint.y - textContainerOrigin.y
        )
        var fraction: CGFloat = 0
        let charIdx = lm.characterIndex(
            for: containerPoint,
            in: tc,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )
        guard charIdx < storage.length,
              let attachment = storage.attribute(.attachment, at: charIdx, effectiveRange: nil) as? PathTokenAttachment else {
            return nil
        }
        let glyphRange = lm.glyphRange(
            forCharacterRange: NSRange(location: charIdx, length: 1),
            actualCharacterRange: nil
        )
        let rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        guard rect.insetBy(dx: -2, dy: -2).contains(containerPoint) else {
            return nil
        }
        return (charIdx, attachment)
    }

    private func ensureTooltipPanel() -> (NSPanel, NSTextField, NSView, NSView) {
        if let panel = tooltipPanel,
           let label = tooltipLabel,
           let box = tooltipBox,
           let tintView = tooltipTintView {
            return (panel, label, box, tintView)
        }

        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces]

        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = FlatDesign.codeRadius
        box.layer?.cornerCurve = .continuous
        box.layer?.borderWidth = 1
        box.layer?.masksToBounds = true

        let tintView = NSView()
        tintView.wantsLayer = true
        tintView.autoresizingMask = [.width, .height]

        let label = NSTextField(labelWithString: "")
        label.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.isSelectable = false
        label.isEditable = false
        label.drawsBackground = false
        label.isBezeled = false

        box.addSubview(tintView)
        box.addSubview(label)
        panel.contentView = box

        self.tooltipPanel = panel
        self.tooltipBox = box
        self.tooltipTintView = tintView
        self.tooltipLabel = label
        return (panel, label, box, tintView)
    }

    private func showTooltip(for attachment: PathTokenAttachment) {
        guard let window,
              let lm = layoutManager,
              let tc = textContainer,
              let charIdx = index(of: attachment),
              !attachment.tooltipText.isEmpty else { return }

        lm.ensureLayout(for: tc)
        let glyphRange = lm.glyphRange(
            forCharacterRange: NSRange(location: charIdx, length: 1),
            actualCharacterRange: nil
        )
        let rectInView = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let visibleTokenRect = rectInView.intersection(visibleRect)
        guard !visibleTokenRect.isEmpty else { return }

        let rectInWindow = convert(visibleTokenRect, to: nil)
        let rectInScreen = window.convertToScreen(rectInWindow)

        let (panel, label, box, tintView) = ensureTooltipPanel()
        panel.appearance = effectiveAppearance

        let text = attachment.tooltipText
        let font = label.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let maxLabelWidth: CGFloat = 560
        let measured = (text as NSString).size(withAttributes: [.font: font])
        let labelWidth = min(ceil(measured.width) + 2, maxLabelWidth)
        let labelHeight = ceil(measured.height)
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let totalSize = NSSize(width: labelWidth + padX * 2, height: labelHeight + padY * 2)

        label.stringValue = text
        label.frame = NSRect(x: padX, y: padY, width: labelWidth, height: labelHeight)
        box.frame = NSRect(origin: .zero, size: totalSize)
        tintView.frame = box.bounds

        effectiveAppearance.performAsCurrentDrawingAppearance {
            box.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            tintView.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
            box.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }

        var originX = round(rectInScreen.midX - totalSize.width / 2)
        var originY = round(rectInScreen.maxY + 6)

        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            let minX = visible.minX + 8
            let maxX = max(minX, visible.maxX - totalSize.width - 8)
            originX = min(max(originX, minX), maxX)
            if originY + totalSize.height > visible.maxY - 8 {
                originY = round(rectInScreen.minY - totalSize.height - 6)
            }
            originY = max(originY, visible.minY + 8)
        }

        panel.setFrame(NSRect(origin: NSPoint(x: originX, y: originY), size: totalSize), display: true)
        panel.orderFrontRegardless()
    }

    func serializedString(in range: NSRange? = nil) -> String {
        guard let storage = textStorage, storage.length > 0 else { return "" }
        let targetRange = range ?? NSRange(location: 0, length: storage.length)
        let nsString = storage.string as NSString
        var output = ""

        storage.enumerateAttribute(.attachment, in: targetRange, options: []) { value, subRange, _ in
            if let attachment = value as? PathTokenAttachment {
                output += attachment.rawText
            } else {
                output += nsString.substring(with: subRange)
            }
        }
        return output
    }

    private func serializedSelectedString() -> String? {
        let range = selectedRange()
        guard range.length > 0 else { return nil }
        return serializedString(in: range)
    }

    func measuredContentHeight(minHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return minHeight }
        if bounds.width > 0 {
            lm.ensureLayout(for: tc)
        }
        let used = lm.usedRect(for: tc)
        let rawHeight = ceil(used.height + textContainerInset.height * 2)
        return min(max(rawHeight, minHeight), maxHeight)
    }

    var canAcceptFileDrop: (() -> Bool)?
    var onFileDragStateChange: ((Bool) -> Void)?
    var onDropFileURLs: (([URL]) -> Void)?

    private var isHandlingFileDrag = false

    private func canAcceptFileDrag(from sender: any NSDraggingInfo) -> Bool {
        guard canAcceptFileDrop?() == true else { return false }
        return FileDropHelper.hasFileURLs(in: sender.draggingPasteboard)
    }

    private func acceptedFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        guard canAcceptFileDrop?() == true else { return [] }
        return FileDropHelper.extractFileURLs(from: sender.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if canAcceptFileDrag(from: sender) {
            hideTooltip()
            isHandlingFileDrag = true
            onFileDragStateChange?(true)
            return .copy
        }
        isHandlingFileDrag = false
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if canAcceptFileDrag(from: sender) {
            if !isHandlingFileDrag {
                hideTooltip()
                isHandlingFileDrag = true
                onFileDragStateChange?(true)
            }
            return .copy
        }
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
            return
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if isHandlingFileDrag || canAcceptFileDrag(from: sender) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = acceptedFileURLs(from: sender)
        if !urls.isEmpty {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
            onDropFileURLs?(urls)
            return true
        }
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
            return false
        }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
            return
        }
        super.concludeDragOperation(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if isHandlingFileDrag {
            isHandlingFileDrag = false
            onFileDragStateChange?(false)
            return
        }
        super.draggingEnded(sender)
    }
}

struct PathTokenTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var contentHeight: CGFloat

    let placeholder: String
    let focusTrigger: Int
    var collapseNonExistentPaths: Bool = false
    var undoResetTrigger: Int = 0
    var minHeight: CGFloat = 20
    var maxHeight: CGFloat = 66
    var canAcceptFileDrop: (() -> Bool)? = nil
    var onFileDragStateChange: ((Bool) -> Void)? = nil
    var onDropFileURLs: (([URL]) -> Void)? = nil
    var onTextChange: ((String) -> Void)? = nil

    static let baseFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let tokenFont = NSFont.systemFont(ofSize: 14, weight: .medium)

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = TokenPromptTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.drawsBackground = false
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.controlAccentColor
        textView.font = Self.baseFont
        textView.typingAttributes = Self.baseTypingAttributes
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: minHeight)
        textView.autoresizingMask = [.width]
        textView.placeholder = placeholder

        let coordinator = context.coordinator
        textView.onExpandTokenAttachment = { [weak coordinator] attachment in
            coordinator?.expandToken(attachment)
        }
        textView.onWillMouseDown = { [weak coordinator] isTokenHit in
            coordinator?.handleWillMouseDown(isTokenHit: isTokenHit)
        }
        textView.onLayoutMetricsChanged = { [weak coordinator] in
            coordinator?.scheduleHeightUpdate()
        }
        textView.canAcceptFileDrop = { [weak coordinator] in
            coordinator?.parent.canAcceptFileDrop?() ?? false
        }
        textView.onFileDragStateChange = { [weak coordinator] isActive in
            coordinator?.parent.onFileDragStateChange?(isActive)
        }
        textView.onDropFileURLs = { [weak coordinator] urls in
            coordinator?.parent.onDropFileURLs?(urls)
        }
        if !textView.registeredDraggedTypes.contains(.fileURL) {
            textView.registerForDraggedTypes(textView.registeredDraggedTypes + [.fileURL])
        }

        scrollView.documentView = textView
        coordinator.textView = textView
        coordinator.scrollView = scrollView
        coordinator.lastFocusTrigger = focusTrigger
        coordinator.lastCollapseNonExistentPaths = collapseNonExistentPaths
        coordinator.lastUndoResetTrigger = undoResetTrigger

        coordinator.rebuildFromRawText(text, moveCaretToEnd: true, recordsUndo: false)
        coordinator.scheduleHeightUpdate()
        coordinator.scheduleFocus()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        guard let textView = coordinator.textView else { return }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
        }

        let modeChanged = coordinator.lastCollapseNonExistentPaths != collapseNonExistentPaths
        coordinator.lastCollapseNonExistentPaths = collapseNonExistentPaths

        let shouldResetUndo = coordinator.lastUndoResetTrigger != undoResetTrigger
        coordinator.lastUndoResetTrigger = undoResetTrigger

        let currentSerialized = textView.serializedString()
        let textChanged = currentSerialized != text
        if shouldResetUndo {
            coordinator.rebuildFromRawText(
                text,
                moveCaretToEnd: textChanged,
                recordsUndo: false,
                discardMarkedText: true
                
            )
            textView.undoManager?.removeAllActions()
            coordinator.scheduleHeightUpdate()
        } else if !textView.hasMarkedText() && (textChanged || modeChanged) {
            coordinator.rebuildFromRawText(
                text,
                moveCaretToEnd: textChanged,
                recordsUndo: textChanged
            )
            coordinator.scheduleHeightUpdate()
        }

        if coordinator.lastFocusTrigger != focusTrigger {
            coordinator.lastFocusTrigger = focusTrigger
            coordinator.scheduleFocus()
        }
    }

    fileprivate static var baseTypingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor
        ]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private struct PendingReplacement {
            let range: NSRange
            let replacement: NSAttributedString
        }

        var parent: PathTokenTextView
        weak var textView: TokenPromptTextView?
        weak var scrollView: NSScrollView?
        var lastFocusTrigger: Int = 0
        var lastCollapseNonExistentPaths: Bool = false
        var lastUndoResetTrigger: Int = 0

        private var isApplyingInternalEdit = false
        private var heightUpdateScheduled = false
        private var editingTokenRange: NSRange? = nil
        private var deferredCollapseTask: Task<Void, Never>? = nil
        private var isDeferringCollapseForTokenClick = false
        private var wasMarkedTextActive = false

        init(parent: PathTokenTextView) {
            self.parent = parent
        }

        func scheduleFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let textView = self.textView,
                      let window = textView.window,
                      window.isVisible else { return }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
                let end = textView.textStorage?.length ?? 0
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }

        func handleWillMouseDown(isTokenHit: Bool) {
            if isTokenHit {
                guard editingTokenRange != nil else { return }
                scheduleDeferredCollapse()
            } else if isDeferringCollapseForTokenClick {
                cancelPendingCollapse()
            }
        }

        private func scheduleDeferredCollapse() {
            deferredCollapseTask?.cancel()
            isDeferringCollapseForTokenClick = true
            let delayNanos = UInt64((NSEvent.doubleClickInterval + 0.05) * 1_000_000_000)
            deferredCollapseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNanos)
                guard !Task.isCancelled, let self else { return }
                self.deferredCollapseTask = nil
                self.isDeferringCollapseForTokenClick = false
                self.collapseIfOutsideEditingToken()
            }
        }

        private func cancelPendingCollapse() {
            deferredCollapseTask?.cancel()
            deferredCollapseTask = nil
            isDeferringCollapseForTokenClick = false
        }

        private func collapseIfOutsideEditingToken() {
            guard !isApplyingInternalEdit,
                  let textView,
                  !textView.hasMarkedText(),
                  let edit = editingTokenRange else { return }

            let sel = textView.selectedRange()
            guard sel.length == 0 else { return }

            let isInside = sel.location >= edit.location && sel.location <= NSMaxRange(edit)
            if !isInside {
                editingTokenRange = nil
                normalizeAndCollapseTokens(in: textView)
                textView.typingAttributes = PathTokenTextView.baseTypingAttributes
                textView.hideTooltip()
                textView.needsDisplay = true
                scheduleHeightUpdate()
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            DispatchQueue.main.async { [weak self] in
                self?.parent.isFocused = true
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            cancelPendingCollapse()
            textView?.hideTooltip()
            DispatchQueue.main.async { [weak self] in
                self?.parent.isFocused = false
            }
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isApplyingInternalEdit,
                  let edit = editingTokenRange,
                  let replacement = replacementString else { return true }

            let delta = (replacement as NSString).length - affectedCharRange.length
            let editEnd = NSMaxRange(edit)
            let changeEnd = NSMaxRange(affectedCharRange)

            if isDeferringCollapseForTokenClick {
                cancelPendingCollapse()
                if changeEnd <= edit.location || affectedCharRange.location >= editEnd {
                    editingTokenRange = nil
                    return true
                }
            }

            let hasWS = replacement.contains(where: \.isWhitespace)
            let hasNewline = replacement.contains(where: \.isNewline)
            let allowWSInsideQuotes = !hasNewline && (textView.textStorage.map {
                Self.isInsideBalancedQuotes(
                    in: $0.string as NSString,
                    editRange: edit,
                    affectedRange: affectedCharRange
                )
            } ?? false)

            if changeEnd <= edit.location {
                editingTokenRange = NSRange(location: edit.location + delta, length: edit.length)
            } else if affectedCharRange.location > editEnd || (affectedCharRange.location == editEnd && !(delta > 0 && !hasWS)) {
                if affectedCharRange.location == editEnd && hasWS {
                    editingTokenRange = nil
                }
            } else if affectedCharRange.location >= edit.location && changeEnd <= editEnd {
                if hasWS && !allowWSInsideQuotes {
                    editingTokenRange = nil
                } else {
                    let newLength = edit.length + delta
                    editingTokenRange = newLength > 0 ? NSRange(location: edit.location, length: newLength) : nil
                }
            } else {
                editingTokenRange = nil
            }

            return true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isDeferringCollapseForTokenClick else { return }
            collapseIfOutsideEditingToken()
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingInternalEdit, let textView else { return }

            let isUndoOrRedo = (textView.undoManager?.isUndoing ?? false)
                || (textView.undoManager?.isRedoing ?? false)
            let isMarked = textView.hasMarkedText()

            if isUndoOrRedo {
                cancelPendingCollapse()
                editingTokenRange = nil
                wasMarkedTextActive = false
            } else if isMarked {
                wasMarkedTextActive = true
            } else {
                if isDeferringCollapseForTokenClick {
                    cancelPendingCollapse()
                }
                if wasMarkedTextActive {
                    wasMarkedTextActive = false
                    if let edit = editingTokenRange, let storage = textView.textStorage {
                        editingTokenRange = Self.resyncedTokenRange(
                            in: storage.string as NSString,
                            startingAt: edit.location,
                            caretLocation: textView.selectedRange().location
                        )
                    }
                }
                normalizeAndCollapseTokens(in: textView)
            }

            let serialized = textView.serializedString()
            if parent.text != serialized {
                parent.text = serialized
            }
            parent.onTextChange?(serialized)
            textView.typingAttributes = PathTokenTextView.baseTypingAttributes
            textView.hideTooltip()
            scheduleHeightUpdate()
        }

        func expandToken(_ targetAttachment: PathTokenAttachment) {
            guard let textView, let storage = textView.textStorage else { return }
            cancelPendingCollapse()
            wasMarkedTextActive = false

            if editingTokenRange != nil {
                editingTokenRange = nil
                normalizeAndCollapseTokens(in: textView)
            }

            guard let charIndex = textView.index(of: targetAttachment) else {
                return
            }

            isApplyingInternalEdit = true
            defer { isApplyingInternalEdit = false }

            let tokenRange = NSRange(location: charIndex, length: 1)
            let replacement = NSAttributedString(
                string: targetAttachment.rawText,
                attributes: PathTokenTextView.baseTypingAttributes
            )
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(in: tokenRange, replacementString: replacement.string) else { return }

            storage.beginEditing()
            storage.replaceCharacters(in: tokenRange, with: replacement)
            storage.endEditing()
            textView.didChangeText()

            let rawLen = (targetAttachment.rawText as NSString).length
            editingTokenRange = NSRange(location: charIndex, length: rawLen)
            textView.setSelectedRange(NSRange(location: charIndex + rawLen, length: 0))
            textView.typingAttributes = PathTokenTextView.baseTypingAttributes
            textView.hideTooltip()
            textView.needsDisplay = true

            let serialized = textView.serializedString()
            parent.text = serialized
            parent.onTextChange?(serialized)
            scheduleHeightUpdate()
        }

        func rebuildFromRawText(
            _ raw: String,
            moveCaretToEnd: Bool,
            recordsUndo: Bool = true,
            discardMarkedText: Bool = false
        ) {
            guard let textView, let storage = textView.textStorage else { return }
            isApplyingInternalEdit = true
            defer { isApplyingInternalEdit = false }

            if discardMarkedText && textView.hasMarkedText() {
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }

            cancelPendingCollapse()
            wasMarkedTextActive = false
            editingTokenRange = nil
            let oldCaret = textView.selectedRange().location
            let built = Self.buildAttributedString(
                from: raw,
                collapseNonExistentPaths: parent.collapseNonExistentPaths
            )

            if recordsUndo && textView.window != nil {
                let fullRange = NSRange(location: 0, length: storage.length)
                textView.breakUndoCoalescing()
                if textView.shouldChangeText(in: fullRange, replacementString: built.string) {
                    storage.beginEditing()
                    storage.replaceCharacters(in: fullRange, with: built)
                    storage.endEditing()
                    textView.didChangeText()
                }
            } else {
                let lengthOrTextChanged = storage.string != built.string
                storage.beginEditing()
                storage.setAttributedString(built)
                storage.endEditing()
                if lengthOrTextChanged {
                    textView.undoManager?.removeAllActions()
                }
            }

            let newLength = storage.length
            let nextCaret = moveCaretToEnd ? newLength : min(oldCaret, newLength)
            textView.setSelectedRange(NSRange(location: nextCaret, length: 0))
            textView.typingAttributes = PathTokenTextView.baseTypingAttributes
            textView.hideTooltip()
            textView.needsDisplay = true
        }

        func scheduleHeightUpdate() {
            guard !heightUpdateScheduled else { return }
            heightUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.heightUpdateScheduled = false
                guard let textView = self.textView else { return }
                let measured = textView.measuredContentHeight(
                    minHeight: self.parent.minHeight,
                    maxHeight: self.parent.maxHeight
                )
                self.scrollView?.hasVerticalScroller = measured >= self.parent.maxHeight
                if abs(self.parent.contentHeight - measured) >= 0.5 {
                    self.parent.contentHeight = measured
                }
            }
        }

        private func normalizeAndCollapseTokens(in textView: TokenPromptTextView) {
            guard let storage = textView.textStorage, storage.length > 0 else { return }

            let currentSelection = textView.selectedRange()
            let caret = currentSelection.location
            let hasSelection = currentSelection.length > 0

            struct Piece {
                let isToken: Bool
                let text: String
                let attachment: PathTokenAttachment?
            }

            var pieces: [Piece] = []
            let nsString = storage.string as NSString
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
                if let attachment = value as? PathTokenAttachment {
                    for _ in 0..<range.length {
                        pieces.append(Piece(isToken: true, text: "\u{FFFC}", attachment: attachment))
                    }
                } else {
                    pieces.append(Piece(isToken: false, text: nsString.substring(with: range), attachment: nil))
                }
            }

            var pending: [PendingReplacement] = []
            var oldOffset = 0
            var outOffset = 0
            var mappedCaret: Int? = nil
            var nextEditingRange: NSRange? = nil

            func isNonWhitespaceChar(_ ch: Character?) -> Bool {
                guard let ch else { return false }
                return !ch.isWhitespace
            }

            for i in pieces.indices {
                let piece = pieces[i]
                if piece.isToken, let attachment = piece.attachment {
                    let touchesPrev = i > 0 && (pieces[i - 1].isToken || isNonWhitespaceChar(pieces[i - 1].text.last))
                    let touchesNext = i + 1 < pieces.count && (pieces[i + 1].isToken || isNonWhitespaceChar(pieces[i + 1].text.first))

                    if !hasSelection && caret == oldOffset {
                        mappedCaret = outOffset
                    }

                    if touchesPrev || touchesNext {
                        let isQuotedBalanced = attachment.rawText.count >= 2 && (
                            (attachment.rawText.hasPrefix("\"") && attachment.rawText.hasSuffix("\"")) ||
                            (attachment.rawText.hasPrefix("'") && attachment.rawText.hasSuffix("'"))
                        )
                        let touchesToken = (i > 0 && pieces[i - 1].isToken) || (i + 1 < pieces.count && pieces[i + 1].isToken)
                        let shouldExpand = isQuotedBalanced ? touchesToken : (touchesPrev || touchesNext)

                        if shouldExpand {
                            let rawLen = (attachment.rawText as NSString).length
                            pending.append(PendingReplacement(
                                range: NSRange(location: oldOffset, length: 1),
                                replacement: NSAttributedString(
                                    string: attachment.rawText,
                                    attributes: PathTokenTextView.baseTypingAttributes
                                )
                            ))
                            outOffset += rawLen
                        } else {
                            outOffset += 1
                        }
                    } else {
                        outOffset += 1
                    }

                    oldOffset += 1
                    if !hasSelection && caret == oldOffset {
                        mappedCaret = outOffset
                    }
                } else {
                    let segment = piece.text
                    let segLen = (segment as NSString).length
                    let localCaret: Int? = (!hasSelection && caret >= oldOffset && caret <= oldOffset + segLen)
                        ? (caret - oldOffset)
                        : nil

                    let suppressedLocal: NSRange?
                    if let edit = editingTokenRange {
                        let inter = NSIntersectionRange(edit, NSRange(location: oldOffset, length: segLen))
                        suppressedLocal = inter.length > 0
                            ? NSRange(location: inter.location - oldOffset, length: inter.length)
                            : nil
                    } else {
                        suppressedLocal = nil
                    }

                    let converted = Self.collapsePlainSegment(
                        segment,
                        globalBaseOffset: oldOffset,
                        outStartOffset: outOffset,
                        localCaretUTF16: localCaret,
                        suppressedLocalRange: suppressedLocal,
                        collapseNonExistentPaths: parent.collapseNonExistentPaths
                    )
                    pending.append(contentsOf: converted.replacements)
                    if let mappedC = converted.mappedCaret {
                        mappedCaret = mappedC
                    }
                    if let mappedE = converted.mappedEditingRange {
                        nextEditingRange = mappedE
                    }
                    outOffset += converted.newLength
                    oldOffset += segLen
                }
            }

            guard !pending.isEmpty else { return }

            isApplyingInternalEdit = true
            defer { isApplyingInternalEdit = false }

            textView.breakUndoCoalescing()
            let ranges = pending.map { NSValue(range: $0.range) }
            let strings = pending.map { $0.replacement.string }
            guard textView.shouldChangeText(inRanges: ranges, replacementStrings: strings) else { return }

            storage.beginEditing()
            for item in pending.reversed() {
                storage.replaceCharacters(in: item.range, with: item.replacement)
            }
            storage.endEditing()
            textView.didChangeText()

            editingTokenRange = nextEditingRange
            if !hasSelection {
                let finalCaret = min(mappedCaret ?? storage.length, storage.length)
                textView.setSelectedRange(NSRange(location: finalCaret, length: 0))
            }
            textView.typingAttributes = PathTokenTextView.baseTypingAttributes
            textView.hideTooltip()
            textView.needsDisplay = true
        }

        private static func buildAttributedString(
            from raw: String,
            collapseNonExistentPaths: Bool
        ) -> NSAttributedString {
            let output = NSMutableAttributedString()
            guard !raw.isEmpty else { return output }
            let nsRaw = raw as NSString
            var cursor = raw.startIndex

            func appendPlain(_ range: Range<String.Index>) {
                guard range.lowerBound < range.upperBound else { return }
                let startU16 = range.lowerBound.utf16Offset(in: raw)
                let endU16 = range.upperBound.utf16Offset(in: raw)
                let str = nsRaw.substring(with: NSRange(location: startU16, length: endU16 - startU16))
                output.append(NSAttributedString(string: str, attributes: PathTokenTextView.baseTypingAttributes))
            }

            for token in scanTokens(in: raw) {
                if cursor < token.startIdx {
                    appendPlain(cursor..<token.startIdx)
                }
                if shouldCollapse(token),
                   let attachment = makePathAttachment(
                       raw: token.raw,
                       unquoted: token.unquoted,
                       collapseNonExistentPaths: collapseNonExistentPaths
                   ) {
                    output.append(tokenAttributedString(attachment))
                } else {
                    appendPlain(token.startIdx..<token.endIdx)
                }
                cursor = token.endIdx
            }
            if cursor < raw.endIndex {
                appendPlain(cursor..<raw.endIndex)
            }
            return output
        }

        private static func tokenAttributedString(_ attachment: PathTokenAttachment) -> NSAttributedString {
            NSAttributedString(attachment: attachment)
        }

        private struct ScanToken {
            let startIdx: String.Index
            let endIdx: String.Index
            let raw: String
            let unquoted: String
            let wasQuoted: Bool
            let isBalanced: Bool
            let followedByWhitespace: Bool
        }

        private static func shouldCollapse(_ token: ScanToken) -> Bool {
            guard token.isBalanced else { return false }
            if token.followedByWhitespace { return true }
            if token.wasQuoted && !token.unquoted.hasSuffix("/") {
                return true
            }
            return false
        }

        private static func startsQuotedPath(in text: String, from quoteIdx: String.Index) -> Bool {
            let afterQuote = text.index(after: quoteIdx)
            guard afterQuote < text.endIndex else { return false }
            let rest = text[afterQuote...]
            return rest.hasPrefix("/") || rest.hasPrefix("~/")
        }

        private static func collapsePlainSegment(
            _ text: String,
            globalBaseOffset: Int,
            outStartOffset: Int,
            localCaretUTF16: Int?,
            suppressedLocalRange: NSRange?,
            collapseNonExistentPaths: Bool
        ) -> (
            replacements: [PendingReplacement],
            newLength: Int,
            mappedCaret: Int?,
            mappedEditingRange: NSRange?
        ) {
            guard !text.isEmpty else {
                return ([], 0, localCaretUTF16.map { outStartOffset + $0 }, nil)
            }

            let tokens = scanTokens(in: text)
            var cursor = text.startIndex
            var outLen = 0
            var replacements: [PendingReplacement] = []
            var mappedCaret: Int? = nil
            var mappedEditingRange: NSRange? = nil

            func utf16Offset(of index: String.Index) -> Int {
                index.utf16Offset(in: text)
            }

            func handlePlain(_ range: Range<String.Index>) {
                guard range.lowerBound < range.upperBound else { return }
                let startU16 = utf16Offset(of: range.lowerBound)
                let endU16 = utf16Offset(of: range.upperBound)
                let len = endU16 - startU16
                if let c = localCaretUTF16, mappedCaret == nil, c >= startU16 && c <= endU16 {
                    mappedCaret = outStartOffset + outLen + (c - startU16)
                }
                if let sup = suppressedLocalRange {
                    let inter = NSIntersectionRange(sup, NSRange(location: startU16, length: len))
                    if inter.length > 0 {
                        mappedEditingRange = NSRange(
                            location: outStartOffset + outLen + (inter.location - startU16),
                            length: inter.length
                        )
                    }
                }
                outLen += len
            }

            for token in tokens {
                if cursor < token.startIdx {
                    handlePlain(cursor..<token.startIdx)
                }

                let startU16 = utf16Offset(of: token.startIdx)
                let endU16 = utf16Offset(of: token.endIdx)
                let tokRange = NSRange(location: startU16, length: endU16 - startU16)
                let isSuppressed = suppressedLocalRange.map { NSIntersectionRange(tokRange, $0).length > 0 } ?? false

                if !isSuppressed && shouldCollapse(token),
                   let attachment = makePathAttachment(
                       raw: token.raw,
                       unquoted: token.unquoted,
                       collapseNonExistentPaths: collapseNonExistentPaths
                   ) {
                    if let c = localCaretUTF16, mappedCaret == nil, c >= startU16 && c <= endU16 {
                        mappedCaret = outStartOffset + outLen + 1
                    }
                    replacements.append(PendingReplacement(
                        range: NSRange(location: globalBaseOffset + startU16, length: tokRange.length),
                        replacement: tokenAttributedString(attachment)
                    ))
                    outLen += 1
                } else {
                    handlePlain(token.startIdx..<token.endIdx)
                }
                cursor = token.endIdx
            }

            if cursor < text.endIndex {
                handlePlain(cursor..<text.endIndex)
            }

            if mappedCaret == nil, localCaretUTF16 != nil {
                mappedCaret = outStartOffset + outLen
            }

            return (replacements, outLen, mappedCaret, mappedEditingRange)
        }

        private static func scanTokens(in text: String) -> [ScanToken] {
            var results: [ScanToken] = []
            var idx = text.startIndex

            while idx < text.endIndex {
                while idx < text.endIndex && text[idx].isWhitespace {
                    idx = text.index(after: idx)
                }
                guard idx < text.endIndex else { break }

                let start = idx
                let ch = text[idx]
                var unquoted = ""
                var wasQuoted = false
                var isBalanced = true

                if ch == "\"" || ch == "'" {
                    let quote = ch
                    wasQuoted = true
                    isBalanced = false
                    idx = text.index(after: idx)
                    while idx < text.endIndex {
                        let cur = text[idx]
                        if cur == "\\" && quote == "\"" {
                            let next = text.index(after: idx)
                            if next < text.endIndex {
                                unquoted.append(text[next])
                                idx = text.index(after: next)
                                continue
                            }
                        }
                        if cur == quote {
                            isBalanced = true
                            idx = text.index(after: idx)
                            break
                        }
                        unquoted.append(cur)
                        idx = text.index(after: idx)
                    }
                } else {
                    while idx < text.endIndex && !text[idx].isWhitespace {
                        let cur = text[idx]
                        if cur == "\\" {
                            let next = text.index(after: idx)
                            if next < text.endIndex {
                                let escaped = text[next]
                                if escaped.isWhitespace || escaped == "\\" || escaped == "\"" || escaped == "'" || escaped == "(" || escaped == ")" || escaped == "&" {
                                    unquoted.append(escaped)
                                    idx = text.index(after: next)
                                    continue
                                }
                            }
                        }
                        if (cur == "\"" || cur == "'") && startsQuotedPath(in: text, from: idx) {
                            break
                        }
                        unquoted.append(cur)
                        idx = text.index(after: idx)
                    }
                }

                let followedByWS = idx < text.endIndex && text[idx].isWhitespace
                let raw = String(text[start..<idx])
                results.append(ScanToken(
                    startIdx: start,
                    endIdx: idx,
                    raw: raw,
                    unquoted: unquoted,
                    wasQuoted: wasQuoted,
                    isBalanced: isBalanced,
                    followedByWhitespace: followedByWS
                ))
            }

            return results
        }

        private static func makePathAttachment(
            raw: String,
            unquoted: String,
            collapseNonExistentPaths: Bool
        ) -> PathTokenAttachment? {
            guard !unquoted.isEmpty, !unquoted.hasPrefix("@") else { return nil }
            guard unquoted.hasPrefix("/") || unquoted.hasPrefix("~/") else { return nil }
            if unquoted == "/" || unquoted == "~/" || unquoted.hasPrefix("//") { return nil }
            if unquoted.contains("&&") { return nil }

            let expanded = (unquoted as NSString).expandingTildeInPath
            let slashCount = unquoted.filter { $0 == "/" }.count
            var isDirObjC: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirObjC)

            if collapseNonExistentPaths {
                guard unquoted.hasPrefix("~/") || slashCount >= 2 || exists else {
                    return nil
                }
            } else {
                guard exists else {
                    return nil
                }
            }

            let hadTrailingSlash = unquoted.hasSuffix("/")
            let cleanURL = URL(fileURLWithPath: expanded).standardizedFileURL
            let isPackage = cleanURL.pathExtension.lowercased() == "app"
            let showAsDirectory = !isPackage && (hadTrailingSlash || (exists && isDirObjC.boolValue))

            let baseName = cleanURL.lastPathComponent.isEmpty ? "/" : cleanURL.lastPathComponent
            let displayText = (showAsDirectory && baseName != "/") ? baseName + "/" : baseName
            let tooltipText = (showAsDirectory && !expanded.hasSuffix("/")) ? expanded + "/" : expanded

            return PathTokenAttachment(
                rawText: raw,
                displayText: displayText,
                tooltipText: tooltipText,
                font: PathTokenTextView.tokenFont
            )
        }

        private static func isInsideBalancedQuotes(
            in nsString: NSString,
            editRange: NSRange,
            affectedRange: NSRange
        ) -> Bool {
            guard editRange.length >= 2,
                  editRange.location >= 0,
                  NSMaxRange(editRange) <= nsString.length else { return false }

            let first = nsString.character(at: editRange.location)
            let last = nsString.character(at: NSMaxRange(editRange) - 1)
            let isDouble = first == 0x22 && last == 0x22 // "
            let isSingle = first == 0x27 && last == 0x27 // '
            guard isDouble || isSingle else { return false }

            if isDouble {
                var backslashes = 0
                var pos = NSMaxRange(editRange) - 2
                while pos > editRange.location && nsString.character(at: pos) == 0x5C {
                    backslashes += 1
                    pos -= 1
                }
                if backslashes % 2 == 1 { return false }
            }

            return affectedRange.location > editRange.location
                && NSMaxRange(affectedRange) < NSMaxRange(editRange)
        }

        private static func resyncedTokenRange(
            in nsString: NSString,
            startingAt start: Int,
            caretLocation: Int
        ) -> NSRange? {
            let totalLen = nsString.length
            guard start >= 0, start < totalLen else { return nil }

            let first = nsString.character(at: start)
            guard first != 0xFFFC else { return nil }
            var idx = start

            if first == 0x22 || first == 0x27 {
                let quote = first
                idx += 1
                while idx < totalLen {
                    let ch = nsString.character(at: idx)
                    if ch == 0xFFFC || ch == 0x0A || ch == 0x0D { break }
                    if ch == 0x5C && quote == 0x22 && idx + 1 < totalLen {
                        let next = nsString.character(at: idx + 1)
                        if next < 0x80 && next != 0x0A && next != 0x0D {
                            idx += 2
                            continue
                        }
                    }
                    idx += 1
                    if ch == quote { break }
                }
            } else {
                while idx < totalLen {
                    let ch = nsString.character(at: idx)
                    if ch == 0xFFFC { break }
                    if ch == 0x5C && idx + 1 < totalLen {
                        let next = nsString.character(at: idx + 1)
                        if isWhitespaceUnit(next) || next == 0x5C || next == 0x22 || next == 0x27 || next == 0x28 || next == 0x29 || next == 0x26 {
                            idx += 2
                            continue
                        }
                    }
                    if isWhitespaceUnit(ch) { break }
                    idx += 1
                }
            }

            let length = idx - start
            guard length > 0 else { return nil }
            let range = NSRange(location: start, length: length)
            guard caretLocation >= range.location && caretLocation <= NSMaxRange(range) else {
                return nil
            }
            return range
        }

        private static func isWhitespaceUnit(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }
}
