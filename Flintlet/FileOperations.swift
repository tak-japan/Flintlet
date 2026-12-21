import AppKit
import Foundation

nonisolated enum FileOperationKind: String, CaseIterable, Identifiable, Equatable, Sendable {
    case copy
    case move
    case rename
    case trash
    case mkdir
    case open
    case reveal
    case info

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copy: return "Copy"
        case .move: return "Move"
        case .rename: return "Rename"
        case .trash: return "Trash"
        case .mkdir: return "New Folder"
        case .open: return "Open"
        case .reveal: return "Reveal"
        case .info: return "Info"
        }
    }

    var badgeText: String {
        title.uppercased()
    }

    var systemImage: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .move: return "arrow.right"
        case .rename: return "pencil"
        case .trash: return "trash"
        case .mkdir: return "folder.badge.plus"
        case .open: return "arrow.up.forward.square"
        case .reveal: return "magnifyingglass"
        case .info: return "info.circle"
        }
    }

    var chipPromptPrefix: String {
        switch self {
        case .mkdir: return "mkdir "
        default: return "\(rawValue) "
        }
    }

    var syntaxHint: String {
        switch self {
        case .copy: return "copy <file...> to <folder.../> (supports &&)"
        case .move: return "move <file...> to <folder/> (single destination)"
        case .rename: return "rename <file> to <new-name>"
        case .trash: return "trash <file-or-folder...>"
        case .mkdir: return "mkdir <folder-path.../>"
        case .open: return "open <file-or-folder...>"
        case .reveal: return "reveal <file-or-folder...>"
        case .info: return "info <file-or-folder...>"
        }
    }

    var isDestructive: Bool {
        self == .trash
    }

    var expectsDestination: Bool {
        switch self {
        case .copy, .move, .rename: return true
        default: return false
        }
    }

    var actionButtonTitle: String {
        switch self {
        case .copy: return "Copy"
        case .move: return "Move"
        case .rename: return "Rename"
        case .trash: return "Move to Trash"
        case .mkdir: return "Create"
        case .open: return "Open"
        case .reveal: return "Reveal"
        case .info: return "Show Info"
        }
    }
}

nonisolated struct FileOperationAction: Identifiable, Equatable, Sendable {
    let id: UUID
    let operation: FileOperationKind
    let sourceURL: URL
    let sourceIsDirectory: Bool
    let destinationURL: URL?
    let uniqueDestinationURL: URL?
    let hasConflict: Bool
    let warningNote: String?
    let shellCommand: String
    /// When reveal targets multiple items in one command, all URLs are selected together in Finder.
    let extraRevealURLs: [URL]

    init(
        operation: FileOperationKind,
        sourceURL: URL,
        sourceIsDirectory: Bool,
        destinationURL: URL? = nil,
        uniqueDestinationURL: URL? = nil,
        hasConflict: Bool = false,
        warningNote: String? = nil,
        shellCommand: String,
        extraRevealURLs: [URL] = []
    ) {
        self.id = UUID()
        self.operation = operation
        self.sourceURL = sourceURL
        self.sourceIsDirectory = sourceIsDirectory
        self.destinationURL = destinationURL
        self.uniqueDestinationURL = uniqueDestinationURL
        self.hasConflict = hasConflict
        self.warningNote = warningNote
        self.shellCommand = shellCommand
        self.extraRevealURLs = extraRevealURLs
    }

    var effectiveDestinationURL: URL? {
        if hasConflict {
            return uniqueDestinationURL ?? destinationURL
        }
        return destinationURL
    }

    var displayLine: String {
        if operation == .reveal && !extraRevealURLs.isEmpty {
            let all = [sourceURL] + extraRevealURLs
            let names = all.map { FileOperationParser.abbreviate($0, isDirectory: false) }
            if names.count <= 3 {
                return names.joined(separator: ", ")
            }
            return "\(names.prefix(2).joined(separator: ", ")) + \(names.count - 2) more"
        }
        let src = FileOperationParser.abbreviate(sourceURL, isDirectory: sourceIsDirectory)
        if let dst = effectiveDestinationURL {
            return "\(src) → \(FileOperationParser.abbreviate(dst, isDirectory: sourceIsDirectory))"
        }
        return src
    }
}

nonisolated struct FileOperationBatchPlan: Equatable, Sendable {
    let actions: [FileOperationAction]
    let stepCount: Int
    let shellCommand: String

    var primaryOperation: FileOperationKind {
        actions.first?.operation ?? .copy
    }

    var hasConflict: Bool {
        actions.contains(where: \.hasConflict)
    }

    var hasDestructive: Bool {
        actions.contains(where: { $0.operation.isDestructive })
    }

    var requiresCommandConfirm: Bool {
        hasConflict || hasDestructive
    }

    var warningNotes: [String] {
        var seen = Set<String>()
        var notes: [String] = []
        for note in actions.compactMap(\.warningNote) where seen.insert(note).inserted {
            notes.append(note)
        }
        return notes
    }

    var badgeText: String {
        if stepCount > 1 {
            return "\(stepCount) STEPS · \(actions.count) ITEMS"
        }
        if actions.count > 1 {
            return "\(primaryOperation.badgeText) · \(actions.count) ITEMS"
        }
        return primaryOperation.badgeText
    }

    var actionButtonTitle: String {
        let allDestructive = !actions.isEmpty && actions.allSatisfy { $0.operation.isDestructive }
        if hasDestructive {
            if allDestructive {
                return actions.count == 1 ? "Move to Trash" : "Trash \(actions.count) Items"
            }
            return "Run & Trash"
        }
        if hasConflict {
            return actions.count == 1 ? "Keep Both" : "Run & Keep Both"
        }
        if stepCount > 1 {
            return "Run \(actions.count) Items"
        }
        if actions.count > 1 {
            return "\(primaryOperation.actionButtonTitle) \(actions.count)"
        }
        return primaryOperation.actionButtonTitle
    }
}

nonisolated enum FileOperationPlan: Equatable, Sendable {
    case idle
    case incomplete(operation: FileOperationKind?, message: String, showInsertToButton: Bool)
    case invalid(operation: FileOperationKind?, message: String)
    case moveMultipleDestinations(segmentIndex: Int, message: String)
    case blocked(message: String, trashSuggestedURLs: [URL], segmentIndex: Int? = nil)
    case ready(FileOperationBatchPlan)
    case unrecognized
}

nonisolated enum FileOperationUndoRecord: Equatable, Sendable {
    case copy(createdURL: URL)
    case move(from: URL, to: URL)
    case rename(from: URL, to: URL)
    case trash(originalURL: URL, trashedURL: URL)
    case mkdir(createdURL: URL)

    var label: String {
        switch self {
        case .copy(let url): return "Copied \(url.lastPathComponent)"
        case .move(_, let to): return "Moved \(to.lastPathComponent)"
        case .rename(let from, let to): return "Renamed \(from.lastPathComponent) → \(to.lastPathComponent)"
        case .trash(let orig, _): return "Trashed \(orig.lastPathComponent)"
        case .mkdir(let url): return "Created \(url.lastPathComponent)/"
        }
    }
}

nonisolated struct FileOperationBatchUndo: Equatable, Sendable {
    let records: [FileOperationUndoRecord]

    var isEmpty: Bool { records.isEmpty }

    var label: String {
        if records.count == 1 {
            return records[0].label
        }
        return "\(records.count) file actions"
    }
}

nonisolated struct FileOperationResult: Equatable, Sendable {
    let isSuccess: Bool
    let summary: String
    let detail: String?
    let shellCommand: String?
    let undoBatch: FileOperationBatchUndo?
    let didMutateFilesystem: Bool
}

nonisolated enum FileOperationParser {
    private struct Token {
        let value: String
        let wasQuoted: Bool
    }

    private enum VirtualEvent {
        case createdFile(String)
        case createdDir(String)
        case copied(from: String, to: String, isDir: Bool)
        case moved(from: String, to: String, isDir: Bool)
        case removed(String)
    }

    private struct VirtualFileSystemState {
        var events: [VirtualEvent] = []

        func status(of url: URL) -> (exists: Bool, isDirectory: Bool) {
            var cur = url.standardizedFileURL.path
            for event in events.reversed() {
                switch event {
                case .createdFile(let path):
                    if cur == path { return (true, false) }
                case .createdDir(let path):
                    if cur == path { return (true, true) }
                case .removed(let path):
                    if cur == path || Self.isStrictDescendant(cur, of: path) {
                        return (false, false)
                    }
                case .copied(let from, let to, let isDir):
                    if cur == to { return (true, isDir) }
                    if isDir && Self.isStrictDescendant(cur, of: to) {
                        cur = Self.rebasedPath(cur, fromPrefix: to, toPrefix: from)
                    }
                case .moved(let from, let to, let isDir):
                    if cur == to { return (true, isDir) }
                    if isDir && Self.isStrictDescendant(cur, of: to) {
                        cur = Self.rebasedPath(cur, fromPrefix: to, toPrefix: from)
                    } else if cur == from || (isDir && Self.isStrictDescendant(cur, of: from)) {
                        return (false, false)
                    }
                }
            }
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: cur, isDirectory: &isDir)
            return (exists, isDir.boolValue)
        }

        mutating func record(_ event: VirtualEvent) {
            events.append(event)
        }

        private static func isStrictDescendant(_ path: String, of ancestor: String) -> Bool {
            if ancestor == "/" { return path != "/" }
            return path.hasPrefix(ancestor + "/")
        }

        private static func rebasedPath(_ path: String, fromPrefix: String, toPrefix: String) -> String {
            let suffix = path.dropFirst(fromPrefix.count)
            if toPrefix == "/" {
                return suffix.isEmpty ? "/" : String(suffix)
            }
            return toPrefix + suffix
        }
    }

    private enum SegmentOutcome {
        case actions([FileOperationAction])
        case plan(FileOperationPlan)
    }

    private static let protectedSystemPrefixes: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/cores"
    ]

    static func parse(_ rawInput: String) -> FileOperationPlan {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .idle }

        let segments = splitChainedCommands(trimmed)
        if segments.isEmpty { return .idle }

        var allActions: [FileOperationAction] = []
        var virtualState = VirtualFileSystemState()
        var validStepCount = 0

        for (index, segment) in segments.enumerated() {
            let segTrimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if segTrimmed.isEmpty {
                if index == segments.count - 1 && segments.count > 1 {
                    return .incomplete(
                        operation: nil,
                        message: "Add the next command after && (e.g. copy <file> to <folder/>).",
                        showInsertToButton: false
                    )
                }
                return .invalid(operation: nil, message: "Remove the empty command around &&.")
            }

            switch parseSegment(segTrimmed, segmentIndex: index, virtualState: &virtualState) {
            case .actions(let actions):
                validStepCount += 1
                allActions.append(contentsOf: actions)
            case .plan(let plan):
                return plan
            }
        }

        guard !allActions.isEmpty else { return .idle }
        let combinedCommand = allActions.map(\.shellCommand).filter { !$0.isEmpty }.joined(separator: " && ")
        return .ready(FileOperationBatchPlan(
            actions: allActions,
            stepCount: validStepCount,
            shellCommand: combinedCommand
        ))
    }

    /// Returns the verb of the currently edited (last) segment in a possibly `&&`-chained prompt.
    static func detectActiveOperation(in rawInput: String) -> FileOperationKind? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let segments = splitChainedCommands(trimmed)
        guard let last = segments.last else { return nil }
        let segTrimmed = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !segTrimmed.isEmpty else { return nil }
        return stripVerb(from: segTrimmed).verb
    }

    /// Replaces only the verb of the last (active) `&&` segment, preserving earlier steps.
    static func replaceActiveVerb(in rawInput: String, with op: FileOperationKind) -> String {
        guard !rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return op.chipPromptPrefix
        }
        let segments = splitChainedCommands(rawInput)
        guard let last = segments.last else {
            return op.chipPromptPrefix
        }
        let prefixBeforeLast = String(rawInput[rawInput.startIndex..<last.range.lowerBound])
        let lastTrimmed = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingWSCount = last.text.reversed().prefix(while: { $0.isWhitespace }).count
        let trailingWS = String(last.text.suffix(trailingWSCount))
        let stripped = stripVerb(from: lastTrimmed)

        let updatedLast: String
        if lastTrimmed.isEmpty {
            updatedLast = op.chipPromptPrefix
        } else if stripped.verb != nil || stripped.isPermanentDelete {
            updatedLast = stripped.remainder.isEmpty
                ? op.chipPromptPrefix
                : op.chipPromptPrefix + stripped.remainder + trailingWS
        } else {
            updatedLast = op.chipPromptPrefix + lastTrimmed + trailingWS
        }

        if prefixBeforeLast.isEmpty {
            return updatedLast
        }
        let spacer = prefixBeforeLast.hasSuffix(" ") ? "" : " "
        return prefixBeforeLast + spacer + updatedLast
    }

    /// Replaces `move` (or its alias) with `copy` inside the specified `&&` segment.
    static func replaceMoveWithCopy(in rawInput: String, segmentIndex: Int) -> String {
        let segments = splitChainedCommands(rawInput)
        guard segments.indices.contains(segmentIndex) else { return rawInput }
        let target = segments[segmentIndex]
        let trimmed = target.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = stripVerb(from: trimmed)
        guard stripped.verb == .move else { return rawInput }

        return replacingSegmentPreservingWhitespace(
            in: rawInput,
            segment: target,
            with: "copy " + stripped.remainder
        )
    }

    static func replaceSegment(in rawInput: String, at segmentIndex: Int?, with replacement: String) -> String {
        guard let segmentIndex else { return replacement }
        let segments = splitChainedCommands(rawInput)
        guard segments.indices.contains(segmentIndex) else { return replacement }
        return replacingSegmentPreservingWhitespace(
            in: rawInput,
            segment: segments[segmentIndex],
            with: replacement
        )
    }

    private static func replacingSegmentPreservingWhitespace(
        in rawInput: String,
        segment: SegmentSlice,
        with replacement: String
    ) -> String {
        let leadingWS = String(segment.text.prefix(while: { $0.isWhitespace }))
        let trailingWSCount = segment.text.reversed().prefix(while: { $0.isWhitespace }).count
        let trailingWS = String(segment.text.suffix(trailingWSCount))

        var updated = rawInput
        updated.replaceSubrange(segment.range, with: leadingWS + replacement + trailingWS)
        return updated
    }

    static func abbreviate(_ url: URL, isDirectory: Bool = false) -> String {
        var path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        if path == home {
            path = "~"
        } else if path.hasPrefix(home + "/") {
            path = "~" + path.dropFirst(home.count)
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            || url.pathExtension.lowercased() == "app"
        if isDirectory && !isPackage && !path.hasSuffix("/") {
            path += "/"
        }
        return path
    }

    static func formatPromptPath(_ url: URL, isDirectory: Bool) -> String {
        var path = url.standardizedFileURL.path
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            || url.pathExtension.lowercased() == "app"
        if isDirectory && !isPackage && !path.hasSuffix("/") {
            path += "/"
        }
        let needsQuoting = path.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" })
            || path.contains("&&")
        guard needsQuoting else { return path }

        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func shellQuote(_ arg: String) -> String {
        let safeSet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-")
        if !arg.isEmpty && arg.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return arg
        }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Chain Splitting (`&&` outside quotes and escapes)

    private struct SegmentSlice {
        let range: Range<String.Index>
        let text: String
    }

    private static func splitChainedCommands(_ input: String) -> [SegmentSlice] {
        var slices: [SegmentSlice] = []
        var segmentStart = input.startIndex
        var idx = input.startIndex
        var quote: Character? = nil

        while idx < input.endIndex {
            let ch = input[idx]
            if ch == "\\" && quote != "'" {
                let next = input.index(after: idx)
                if next < input.endIndex {
                    idx = input.index(after: next)
                    continue
                }
            } else if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "&" {
                let next = input.index(after: idx)
                if next < input.endIndex && input[next] == "&" {
                    let range = segmentStart..<idx
                    slices.append(SegmentSlice(range: range, text: String(input[range])))
                    idx = input.index(after: next)
                    segmentStart = idx
                    continue
                }
            }
            idx = input.index(after: idx)
        }

        let tailRange = segmentStart..<input.endIndex
        slices.append(SegmentSlice(range: tailRange, text: String(input[tailRange])))
        return slices
    }

    // MARK: - Segment Planning

    private static func parseSegment(
        _ segment: String,
        segmentIndex: Int,
        virtualState: inout VirtualFileSystemState
    ) -> SegmentOutcome {
        let stripped = stripVerb(from: segment)

        if stripped.isPermanentDelete {
            let suggested = extractSafeTrashSuggestions(from: stripped.remainder, virtualState: virtualState)
            return .plan(.blocked(
                message: "Flintlet never runs permanent deletion (rm). Use Trash instead so you can undo it.",
                trashSuggestedURLs: suggested,
                segmentIndex: segmentIndex
            ))
        }

        guard let op = stripped.verb else {
            return .plan(.unrecognized)
        }

        let tokens = tokenize(stripped.remainder)
        if tokens.isEmpty {
            return .plan(.incomplete(operation: op, message: op.syntaxHint, showInsertToButton: false))
        }

        if op.expectsDestination {
            return parseTwoArgumentSegment(
                op: op,
                tokens: tokens,
                segmentIndex: segmentIndex,
                virtualState: &virtualState
            )
        } else {
            return parseSingleArgumentSegment(
                op: op,
                tokens: tokens,
                virtualState: &virtualState
            )
        }
    }

    private static func parseSingleArgumentSegment(
        op: FileOperationKind,
        tokens: [Token],
        virtualState: inout VirtualFileSystemState
    ) -> SegmentOutcome {
        if let firstAt = tokens.first(where: { $0.value.hasPrefix("@") }) {
            _ = firstAt
            return .plan(.incomplete(operation: op, message: "Select a file or folder from the list.", showInsertToButton: false))
        }

        var resolvedPairs: [(url: URL, hadTrailingSlash: Bool)] = []
        var seenPaths = Set<String>()

        for token in tokens {
            guard let url = resolveAbsoluteURL(from: token.value) else {
                return .plan(.invalid(operation: op, message: "Enter full path(s) starting with / or ~/ (type @ to search)."))
            }
            if seenPaths.insert(url.standardizedFileURL.path).inserted {
                resolvedPairs.append((url, token.value.hasSuffix("/")))
            }
        }

        guard !resolvedPairs.isEmpty else {
            return .plan(.incomplete(operation: op, message: op.syntaxHint, showInsertToButton: false))
        }

        if op == .mkdir {
            var actions: [FileOperationAction] = []
            for pair in resolvedPairs {
                let url = pair.url
                if isProtectedForWrite(url) {
                    return .plan(.blocked(message: "Refusing to create a folder inside a protected system location.", trashSuggestedURLs: []))
                }
                let existing = virtualState.status(of: url)
                if existing.exists {
                    return .plan(.invalid(operation: op, message: "Already exists: \(abbreviate(url, isDirectory: existing.isDirectory))"))
                }
                let parent = url.deletingLastPathComponent()
                let parentStatus = virtualState.status(of: parent)
                guard parentStatus.exists && parentStatus.isDirectory else {
                    return .plan(.invalid(operation: op, message: "Parent folder not found: \(abbreviate(parent, isDirectory: true))"))
                }
                virtualState.record(.createdDir(url.path))
                actions.append(FileOperationAction(
                    operation: .mkdir,
                    sourceURL: url,
                    sourceIsDirectory: true,
                    shellCommand: "mkdir \(shellQuote(url.path))"
                ))
            }
            return .actions(actions)
        }

        if op == .reveal && resolvedPairs.count > 1 {
            for pair in resolvedPairs {
                let status = virtualState.status(of: pair.url)
                guard status.exists else {
                    return .plan(.invalid(operation: op, message: "Not found: \(abbreviate(pair.url, isDirectory: pair.hadTrailingSlash))"))
                }
            }
            let allURLs = resolvedPairs.map(\.url)
            let cmd = "open -R " + allURLs.map { shellQuote($0.path) }.joined(separator: " ")
            return .actions([FileOperationAction(
                operation: .reveal,
                sourceURL: allURLs[0],
                sourceIsDirectory: virtualState.status(of: allURLs[0]).isDirectory,
                shellCommand: cmd,
                extraRevealURLs: Array(allURLs.dropFirst())
            )])
        }

        var actions: [FileOperationAction] = []
        for pair in resolvedPairs {
            let url = pair.url
            let status = virtualState.status(of: url)
            guard status.exists else {
                return .plan(.invalid(operation: op, message: "Not found: \(abbreviate(url, isDirectory: pair.hadTrailingSlash))"))
            }
            if op == .trash && isProtectedForTrash(url) {
                return .plan(.blocked(message: "Refusing to trash a protected system or user root folder.", trashSuggestedURLs: []))
            }

            let cmd: String
            switch op {
            case .trash:
                let appleScriptPath = url.path
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                cmd = "osascript -e \(shellQuote("tell application \"Finder\" to delete (POSIX file \"\(appleScriptPath)\" as alias)"))"
                virtualState.record(.removed(url.path))
            case .open:
                cmd = "open \(shellQuote(url.path))"
            case .reveal:
                cmd = "open -R \(shellQuote(url.path))"
            case .info:
                cmd = "ls -ldh \(shellQuote(url.path))"
            default:
                cmd = ""
            }

            actions.append(FileOperationAction(
                operation: op,
                sourceURL: url,
                sourceIsDirectory: status.isDirectory,
                shellCommand: cmd
            ))
        }
        return .actions(actions)
    }

    private static func parseTwoArgumentSegment(
        op: FileOperationKind,
        tokens: [Token],
        segmentIndex: Int,
        virtualState: inout VirtualFileSystemState
    ) -> SegmentOutcome {
        let split = splitSourceAndDestinationTokens(op: op, tokens: tokens)

        if split.sourceTokens.isEmpty {
            return .plan(.incomplete(operation: op, message: "Select source file(s) or folder(s) (type @).", showInsertToButton: false))
        }
        if split.sourceTokens.contains(where: { $0.value.hasPrefix("@") }) {
            return .plan(.incomplete(operation: op, message: "Select a source file or folder from the list.", showInsertToButton: false))
        }

        // Resolve all source URLs
        var sources: [(url: URL, isDirectory: Bool)] = []
        var seenSources = Set<String>()
        for token in split.sourceTokens {
            guard let srcURL = resolveAbsoluteURL(from: token.value) else {
                return .plan(.invalid(operation: op, message: "Enter full source path(s) starting with / or ~/ (type @ to search)."))
            }
            let status = virtualState.status(of: srcURL)
            guard status.exists else {
                return .plan(.invalid(operation: op, message: "Source not found: \(abbreviate(srcURL, isDirectory: token.value.hasSuffix("/")))"))
            }
            if (op == .move || op == .rename) && isProtectedForTrash(srcURL) {
                return .plan(.blocked(message: "Refusing to \(op.rawValue) a protected system or user root folder.", trashSuggestedURLs: []))
            }
            if seenSources.insert(srcURL.path).inserted {
                sources.append((srcURL, status.isDirectory))
            }
        }

        guard let dstTokens = split.destinationTokens, !dstTokens.isEmpty else {
            let msg = op == .rename
                ? "Add new name: to <new-name>"
                : (op == .move ? "Add destination folder: to <folder/>" : "Add destination folder(s): to <folder.../>")
            return .plan(.incomplete(
                operation: op,
                message: msg,
                showInsertToButton: op != .rename && !split.hasSeparator
            ))
        }

        if dstTokens.contains(where: { $0.value.hasPrefix("@") }) {
            return .plan(.incomplete(operation: op, message: "Select a destination from the list.", showInsertToButton: false))
        }

        // RENAME: strictly 1 source -> 1 filename
        if op == .rename {
            guard sources.count == 1 else {
                return .plan(.invalid(operation: .rename, message: "Rename supports one file or folder at a time."))
            }
            let src = sources[0]
            let newName = dstTokens.map(\.value).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !newName.isEmpty else {
                return .plan(.incomplete(operation: .rename, message: "Add new name: to <new-name>", showInsertToButton: false))
            }
            if newName.contains("/") || newName.hasPrefix("~") {
                return .plan(.invalid(operation: .rename, message: "Rename expects a filename only (use move to change folders)."))
            }
            if newName == "." || newName == ".." {
                return .plan(.invalid(operation: .rename, message: "Invalid filename."))
            }

            let resolvedDst = src.url.deletingLastPathComponent().appendingPathComponent(newName).standardizedFileURL
            if isProtectedForWrite(resolvedDst) {
                return .plan(.blocked(message: "Refusing to write inside a protected system location.", trashSuggestedURLs: []))
            }
            if src.url.path == resolvedDst.path {
                return .plan(.invalid(operation: .rename, message: "Source and destination are identical."))
            }

            var warningNote: String? = nil
            let srcIsPackage = (try? src.url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
                || src.url.pathExtension.lowercased() == "app"
            let oldExt = src.url.pathExtension
            let newExt = resolvedDst.pathExtension
            if (!src.isDirectory || srcIsPackage) && oldExt.caseInsensitiveCompare(newExt) != .orderedSame {
                let before = oldExt.isEmpty ? "none" : ".\(oldExt)"
                let after = newExt.isEmpty ? "none" : ".\(newExt)"
                warningNote = "Extension changes (\(before) → \(after))."
            }

            let isCaseOnly = src.url.lastPathComponent.caseInsensitiveCompare(resolvedDst.lastPathComponent) == .orderedSame
                && src.url.lastPathComponent != resolvedDst.lastPathComponent
            let dstExists = virtualState.status(of: resolvedDst).exists
            let hasConflict = !isCaseOnly && dstExists
            let uniqueDst = hasConflict ? computeUniqueURL(for: resolvedDst, isDirectory: src.isDirectory, virtualState: virtualState) : nil
            if hasConflict, let uniqueDst {
                let conflictNote = "Already exists. Keep Both will save as \(uniqueDst.lastPathComponent)."
                warningNote = warningNote.map { "\($0)\n\(conflictNote)" } ?? conflictNote
            }

            let finalDst = uniqueDst ?? resolvedDst
            let cmd: String
            if isCaseOnly {
                let parent = src.url.deletingLastPathComponent()
                var tempURL = parent.appendingPathComponent(".\(src.url.lastPathComponent).flintlet-tmp")
                var attempt = 2
                while virtualState.status(of: tempURL).exists {
                    tempURL = parent.appendingPathComponent(".\(src.url.lastPathComponent).flintlet-tmp-\(attempt)")
                    attempt += 1
                }
                cmd = "mv -n \(shellQuote(src.url.path)) \(shellQuote(tempURL.path)) && mv -n \(shellQuote(tempURL.path)) \(shellQuote(finalDst.path))"
            } else {
                cmd = "mv -n \(shellQuote(src.url.path)) \(shellQuote(finalDst.path))"
            }
            virtualState.record(.moved(from: src.url.path, to: finalDst.path, isDir: src.isDirectory))

            return .actions([FileOperationAction(
                operation: .rename,
                sourceURL: src.url,
                sourceIsDirectory: src.isDirectory,
                destinationURL: resolvedDst,
                uniqueDestinationURL: uniqueDst,
                hasConflict: hasConflict,
                warningNote: warningNote,
                shellCommand: cmd
            )])
        }

        // Resolve all destination URLs for COPY / MOVE
        var destinations: [(url: URL, hadTrailingSlash: Bool, status: (exists: Bool, isDirectory: Bool))] = []
        var seenDestinations = Set<String>()
        for token in dstTokens {
            let hadTrailingSlash = token.value.hasSuffix("/")
            guard let dstURL = resolveAbsoluteURL(from: token.value) else {
                return .plan(.invalid(operation: op, message: "Enter full destination path(s) starting with / or ~/."))
            }
            let status = virtualState.status(of: dstURL)
            if seenDestinations.insert(dstURL.path).inserted {
                destinations.append((dstURL, hadTrailingSlash, status))
            }
        }

        // User decision: move is strictly single-destination; guide users to copy for multiple folders.
        if op == .move && destinations.count > 1 {
            return .plan(.moveMultipleDestinations(
                segmentIndex: segmentIndex,
                message: "Move supports only a single destination folder to avoid ambiguity. Use copy to place items into multiple folders."
            ))
        }

        let requiresFolderDestinations = sources.count > 1 || destinations.count > 1
        var actions: [FileOperationAction] = []

        // Order: source-major, destination-minor (intuitive for N×M batches)
        for src in sources {
            for dst in destinations {
                let dstIsExistingFolder = dst.status.exists && dst.status.isDirectory
                let resolvedDst: URL

                if dstIsExistingFolder {
                    resolvedDst = dst.url.appendingPathComponent(src.url.lastPathComponent).standardizedFileURL
                } else if dst.hadTrailingSlash {
                    return .plan(.invalid(
                        operation: op,
                        message: "Destination folder not found: \(abbreviate(dst.url, isDirectory: true))"
                    ))
                } else if requiresFolderDestinations {
                    return .plan(.invalid(
                        operation: op,
                        message: "Batch \(op.rawValue) requires existing folder destinations ending with / (not found: \(abbreviate(dst.url, isDirectory: true)))."
                    ))
                } else {
                    let parent = dst.url.deletingLastPathComponent()
                    let parentStatus = virtualState.status(of: parent)
                    guard parentStatus.exists && parentStatus.isDirectory else {
                        return .plan(.invalid(
                            operation: op,
                            message: "Destination folder not found: \(abbreviate(parent, isDirectory: true))"
                        ))
                    }
                    resolvedDst = dst.url
                }

                if isProtectedForWrite(resolvedDst) {
                    return .plan(.blocked(message: "Refusing to write inside a protected system location.", trashSuggestedURLs: []))
                }
                if src.url.path == resolvedDst.path {
                    return .plan(.invalid(operation: op, message: "Source and destination are identical: \(abbreviate(src.url, isDirectory: src.isDirectory))"))
                }
                if src.isDirectory && isDescendant(resolvedDst, of: src.url) {
                    return .plan(.invalid(operation: op, message: "Cannot \(op.rawValue) a folder into itself: \(abbreviate(src.url, isDirectory: true))"))
                }

                let sameParent = src.url.deletingLastPathComponent().standardizedFileURL.path
                    == resolvedDst.deletingLastPathComponent().standardizedFileURL.path
                let isMoveCaseOnly = op == .move
                    && sameParent
                    && src.url.lastPathComponent.caseInsensitiveCompare(resolvedDst.lastPathComponent) == .orderedSame
                    && src.url.lastPathComponent != resolvedDst.lastPathComponent
                let dstExists = virtualState.status(of: resolvedDst).exists
                let hasConflict = !isMoveCaseOnly && dstExists
                let uniqueDst = hasConflict ? computeUniqueURL(for: resolvedDst, isDirectory: src.isDirectory, virtualState: virtualState) : nil
                let warningNote = uniqueDst.map { "Already exists. Keep Both will save as \($0.lastPathComponent)." }
                let finalDst = uniqueDst ?? resolvedDst

                let cmd: String
                if op == .copy {
                    let flags = src.isDirectory ? "-Rn" : "-n"
                    cmd = "cp \(flags) \(shellQuote(src.url.path)) \(shellQuote(finalDst.path))"
                    virtualState.record(.copied(from: src.url.path, to: finalDst.path, isDir: src.isDirectory))
                } else {
                    if isMoveCaseOnly {
                        let parent = src.url.deletingLastPathComponent()
                        var tempURL = parent.appendingPathComponent(".\(src.url.lastPathComponent).flintlet-tmp")
                        var attempt = 2
                        while virtualState.status(of: tempURL).exists {
                            tempURL = parent.appendingPathComponent(".\(src.url.lastPathComponent).flintlet-tmp-\(attempt)")
                            attempt += 1
                        }
                        cmd = "mv -n \(shellQuote(src.url.path)) \(shellQuote(tempURL.path)) && mv -n \(shellQuote(tempURL.path)) \(shellQuote(finalDst.path))"
                    } else {
                        cmd = "mv -n \(shellQuote(src.url.path)) \(shellQuote(finalDst.path))"
                    }
                    virtualState.record(.moved(from: src.url.path, to: finalDst.path, isDir: src.isDirectory))
                }

                actions.append(FileOperationAction(
                    operation: op,
                    sourceURL: src.url,
                    sourceIsDirectory: src.isDirectory,
                    destinationURL: resolvedDst,
                    uniqueDestinationURL: uniqueDst,
                    hasConflict: hasConflict,
                    warningNote: warningNote,
                    shellCommand: cmd
                ))
            }
        }

        return .actions(actions)
    }

    // MARK: - Tokenization & Helpers

    private static func stripVerb(from input: String) -> (verb: FileOperationKind?, remainder: String, isPermanentDelete: Bool) {
        let lower = input.lowercased()
        let mappings: [(String, FileOperationKind?, Bool)] = [
            ("new folder", .mkdir, false),
            ("newfolder", .mkdir, false),
            ("mkdir", .mkdir, false),
            ("フォルダ作成", .mkdir, false),
            ("copy", .copy, false),
            ("cp", .copy, false),
            ("コピー", .copy, false),
            ("move", .move, false),
            ("mv", .move, false),
            ("移動", .move, false),
            ("rename", .rename, false),
            ("rn", .rename, false),
            ("リネーム", .rename, false),
            ("名前変更", .rename, false),
            ("trash", .trash, false),
            ("delete", .trash, false),
            ("del", .trash, false),
            ("remove", .trash, false),
            ("ゴミ箱", .trash, false),
            ("ごみ箱", .trash, false),
            ("削除", .trash, false),
            ("open", .open, false),
            ("開く", .open, false),
            ("reveal", .reveal, false),
            ("show", .reveal, false),
            ("表示", .reveal, false),
            ("info", .info, false),
            ("stat", .info, false),
            ("size", .info, false),
            ("情報", .info, false),
            ("rm", nil, true)
        ]

        for (prefix, op, isPermDelete) in mappings {
            guard lower.hasPrefix(prefix) else { continue }
            let endIdx = input.index(input.startIndex, offsetBy: prefix.count)
            if endIdx == input.endIndex {
                return (op, "", isPermDelete)
            }
            if input[endIdx].isWhitespace {
                let remainder = String(input[endIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (op, remainder, isPermDelete)
            }
        }
        return (nil, input, false)
    }

    private static func extractSafeTrashSuggestions(from remainder: String, virtualState: VirtualFileSystemState) -> [URL] {
        let tokens = tokenize(remainder).filter { $0.wasQuoted || !$0.value.hasPrefix("-") }
        var urls: [URL] = []
        var seen = Set<String>()
        for token in tokens {
            guard let url = resolveAbsoluteURL(from: token.value),
                  virtualState.status(of: url).exists,
                  !isProtectedForTrash(url),
                  seen.insert(url.path).inserted else { continue }
            urls.append(url)
        }
        return urls
    }

    private static func splitSourceAndDestinationTokens(
        op: FileOperationKind,
        tokens: [Token]
    ) -> (sourceTokens: [Token], destinationTokens: [Token]?, hasSeparator: Bool) {
        let separators: Set<String> = op == .rename ? ["to", "->", "→", "as"] : ["to", "->", "→"]
        if let sepIdx = tokens.firstIndex(where: { !$0.wasQuoted && separators.contains($0.value.lowercased()) }) {
            let src = Array(tokens[..<sepIdx])
            let dst = Array(tokens[(sepIdx + 1)...])
            return (src, dst.isEmpty ? nil : dst, true)
        }

        if tokens.count == 2 {
            let t0 = tokens[0].value
            let t1 = tokens[1].value
            if op == .rename && looksLikePath(t0) {
                return ([tokens[0]], [tokens[1]], false)
            }
            if looksLikePath(t0) && !t0.hasSuffix("/") && looksLikePath(t1) && t1.hasSuffix("/") {
                return ([tokens[0]], [tokens[1]], false)
            }
        }

        return (tokens, nil, false)
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var idx = text.startIndex

        while idx < text.endIndex {
            while idx < text.endIndex && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }

            let ch = text[idx]
            if ch == "\"" || ch == "'" {
                let quote = ch
                idx = text.index(after: idx)
                var buf = ""
                while idx < text.endIndex {
                    let cur = text[idx]
                    if cur == "\\" && quote == "\"" {
                        let next = text.index(after: idx)
                        if next < text.endIndex {
                            buf.append(text[next])
                            idx = text.index(after: next)
                            continue
                        }
                    }
                    if cur == quote {
                        idx = text.index(after: idx)
                        break
                    }
                    buf.append(cur)
                    idx = text.index(after: idx)
                }
                tokens.append(Token(value: buf, wasQuoted: true))
            } else {
                var buf = ""
                while idx < text.endIndex && !text[idx].isWhitespace {
                    let cur = text[idx]
                    if cur == "\\" {
                        let next = text.index(after: idx)
                        if next < text.endIndex {
                            let escaped = text[next]
                            if escaped.isWhitespace || escaped == "\\" || escaped == "\"" || escaped == "'" || escaped == "(" || escaped == ")" || escaped == "&" {
                                buf.append(escaped)
                                idx = text.index(after: next)
                                continue
                            }
                        }
                    }
                    buf.append(cur)
                    idx = text.index(after: idx)
                }
                tokens.append(Token(value: buf, wasQuoted: false))
            }
        }

        return tokens
    }

    private static func looksLikePath(_ value: String) -> Bool {
        value.hasPrefix("/") || value.hasPrefix("~/") || value == "~"
    }

    private static func resolveAbsoluteURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("@") else { return nil }
        guard looksLikePath(trimmed) else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    private static func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let c = candidate.standardizedFileURL.path
        let a = ancestor.standardizedFileURL.path
        if a == "/" { return true }
        return c.hasPrefix(a + "/")
    }

    private static func isProtectedForWrite(_ url: URL) -> Bool {
        let candidates = [url.standardizedFileURL.path, url.resolvingSymlinksInPath().path]
        for path in candidates {
            if path == "/" { return true }
            if protectedSystemPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                return true
            }
        }
        return false
    }

    private static func isProtectedForTrash(_ url: URL) -> Bool {
        if isProtectedForWrite(url) { return true }
        let home = NSHomeDirectory()
        let protectedExact: Set<String> = [
            home,
            home + "/Desktop",
            home + "/Documents",
            home + "/Downloads",
            home + "/Library",
            "/Applications",
            "/Users"
        ]
        return protectedExact.contains(url.standardizedFileURL.path)
            || protectedExact.contains(url.resolvingSymlinksInPath().path)
    }

    private static func computeUniqueURL(
        for url: URL,
        isDirectory: Bool,
        virtualState: VirtualFileSystemState
    ) -> URL {
        let dir = url.deletingLastPathComponent()
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            || url.pathExtension.lowercased() == "app"
        let ext = (isDirectory && !isPackage) ? "" : url.pathExtension
        let baseName: String
        if (isDirectory && !isPackage) || ext.isEmpty {
            baseName = url.lastPathComponent
        } else {
            baseName = url.deletingPathExtension().lastPathComponent
        }

        for index in 2...999 {
            let candidateName = ext.isEmpty
                ? "\(baseName) \(index)"
                : "\(baseName) \(index).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !virtualState.status(of: candidate).exists {
                return candidate
            }
        }
        return dir.appendingPathComponent("\(baseName) \(UUID().uuidString.prefix(6))")
    }
}

nonisolated enum FileOperationExecutor {
    @MainActor
    static func execute(_ batch: FileOperationBatchPlan) async -> FileOperationResult {
        var undoRecords: [FileOperationUndoRecord] = []
        var details: [String] = []
        var summaries: [String] = []
        var didMutate = false

        for (index, action) in batch.actions.enumerated() {
            let stepResult: FileOperationResult
            switch action.operation {
            case .open:
                let ok = NSWorkspace.shared.open(action.sourceURL)
                stepResult = FileOperationResult(
                    isSuccess: ok,
                    summary: ok
                        ? "Opened \(action.sourceURL.lastPathComponent)"
                        : "Failed to open \(action.sourceURL.lastPathComponent)",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: nil,
                    didMutateFilesystem: false
                )
            case .reveal:
                let targets = [action.sourceURL] + action.extraRevealURLs
                NSWorkspace.shared.activateFileViewerSelecting(targets)
                let label = targets.count == 1
                    ? "Revealed \(targets[0].lastPathComponent) in Finder"
                    : "Revealed \(targets.count) items in Finder"
                stepResult = FileOperationResult(
                    isSuccess: true,
                    summary: label,
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: nil,
                    didMutateFilesystem: false
                )
            case .copy, .move, .rename, .trash, .mkdir, .info:
                stepResult = await Task.detached(priority: .userInitiated) {
                    performSingleBackground(action)
                }.value
            }

            if stepResult.didMutateFilesystem {
                didMutate = true
            }
            if let records = stepResult.undoBatch?.records {
                undoRecords.append(contentsOf: records)
            }

            if !stepResult.isSuccess {
                let prefix = index > 0 ? "Stopped after \(index)/\(batch.actions.count) — " : ""
                return FileOperationResult(
                    isSuccess: false,
                    summary: prefix + stepResult.summary,
                    detail: details.isEmpty ? stepResult.detail : details.joined(separator: "\n\n"),
                    shellCommand: batch.shellCommand,
                    undoBatch: undoRecords.isEmpty ? nil : FileOperationBatchUndo(records: undoRecords),
                    didMutateFilesystem: didMutate
                )
            }

            summaries.append(stepResult.summary)
            if let d = stepResult.detail, !d.isEmpty {
                details.append(d)
            }
        }

        let finalSummary: String
        if summaries.count == 1 {
            finalSummary = summaries[0]
        } else {
            finalSummary = "Completed \(summaries.count) file actions"
        }

        return FileOperationResult(
            isSuccess: true,
            summary: finalSummary,
            detail: details.isEmpty ? (summaries.count > 1 ? summaries.joined(separator: "\n") : nil) : details.joined(separator: "\n\n"),
            shellCommand: batch.shellCommand,
            undoBatch: undoRecords.isEmpty ? nil : FileOperationBatchUndo(records: undoRecords),
            didMutateFilesystem: didMutate
        )
    }

    static func undo(_ batch: FileOperationBatchUndo) async -> FileOperationResult {
        await Task.detached(priority: .userInitiated) {
            performBatchUndo(batch)
        }.value
    }

    private static func performSingleBackground(_ action: FileOperationAction) -> FileOperationResult {
        let fm = FileManager.default
        let src = action.sourceURL

        do {
            switch action.operation {
            case .copy:
                guard let dst = action.effectiveDestinationURL else {
                    return failure("Missing destination.", command: action.shellCommand)
                }
                try fm.copyItem(at: src, to: dst)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Copied \(src.lastPathComponent) → \(FileOperationParser.abbreviate(dst, isDirectory: action.sourceIsDirectory))",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: FileOperationBatchUndo(records: [.copy(createdURL: dst)]),
                    didMutateFilesystem: true
                )

            case .move:
                guard let dst = action.effectiveDestinationURL else {
                    return failure("Missing destination.", command: action.shellCommand)
                }
                try moveItemHandlingCaseOnly(from: src, to: dst, fm: fm)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Moved \(src.lastPathComponent) → \(FileOperationParser.abbreviate(dst, isDirectory: action.sourceIsDirectory))",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: FileOperationBatchUndo(records: [.move(from: src, to: dst)]),
                    didMutateFilesystem: true
                )

            case .rename:
                guard let dst = action.effectiveDestinationURL else {
                    return failure("Missing new filename.", command: action.shellCommand)
                }
                try moveItemHandlingCaseOnly(from: src, to: dst, fm: fm)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Renamed \(src.lastPathComponent) → \(dst.lastPathComponent)",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: FileOperationBatchUndo(records: [.rename(from: src, to: dst)]),
                    didMutateFilesystem: true
                )

            case .trash:
                var trashedNSURL: NSURL?
                try fm.trashItem(at: src, resultingItemURL: &trashedNSURL)
                let undo: FileOperationBatchUndo? = (trashedNSURL as URL?).map {
                    FileOperationBatchUndo(records: [.trash(originalURL: src, trashedURL: $0)])
                }
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Moved \(src.lastPathComponent) to Trash",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: undo,
                    didMutateFilesystem: true
                )

            case .mkdir:
                try fm.createDirectory(at: src, withIntermediateDirectories: false)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Created folder \(FileOperationParser.abbreviate(src, isDirectory: true))",
                    detail: nil,
                    shellCommand: action.shellCommand,
                    undoBatch: FileOperationBatchUndo(records: [.mkdir(createdURL: src)]),
                    didMutateFilesystem: true
                )

            case .info:
                let detail = buildInfoReport(for: src)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Info: \(src.lastPathComponent)",
                    detail: detail,
                    shellCommand: action.shellCommand,
                    undoBatch: nil,
                    didMutateFilesystem: false
                )

            case .open, .reveal:
                return failure("Unexpected action.", command: action.shellCommand)
            }
        } catch {
            return failure("Failed: \(error.localizedDescription)", command: action.shellCommand)
        }
    }

    private static func performBatchUndo(_ batch: FileOperationBatchUndo) -> FileOperationResult {
        var didMutate = false
        var undoneCount = 0
        var summaries: [String] = []
        var remaining: [FileOperationUndoRecord] = []

        // Reverse order ensures chains like `mkdir a/ && copy x to a/` undo cleanly.
        let reversed = Array(batch.records.reversed())
        for (idx, record) in reversed.enumerated() {
            let outcome = performSingleUndo(record)
            if outcome.didMutateFilesystem {
                didMutate = true
            }
            if !outcome.isSuccess {
                remaining = Array(reversed[idx...].reversed())
                let prefix = undoneCount > 0 ? "Undid \(undoneCount)/\(batch.records.count) — " : ""
                return FileOperationResult(
                    isSuccess: false,
                    summary: prefix + outcome.summary,
                    detail: summaries.isEmpty ? nil : summaries.joined(separator: "\n"),
                    shellCommand: nil,
                    undoBatch: remaining.isEmpty ? nil : FileOperationBatchUndo(records: remaining),
                    didMutateFilesystem: didMutate
                )
            }
            undoneCount += 1
            summaries.append(outcome.summary)
        }

        return FileOperationResult(
            isSuccess: true,
            summary: undoneCount == 1 ? summaries[0] : "Undid \(undoneCount) file actions",
            detail: undoneCount > 1 ? summaries.joined(separator: "\n") : nil,
            shellCommand: nil,
            undoBatch: nil,
            didMutateFilesystem: didMutate
        )
    }

    private static func performSingleUndo(_ record: FileOperationUndoRecord) -> FileOperationResult {
        let fm = FileManager.default
        do {
            switch record {
            case .copy(let createdURL):
                guard fm.fileExists(atPath: createdURL.path) else {
                    return failure("Cannot undo: \(createdURL.lastPathComponent) no longer exists.")
                }
                var trashed: NSURL?
                try fm.trashItem(at: createdURL, resultingItemURL: &trashed)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Undid copy: moved \(createdURL.lastPathComponent) to Trash",
                    detail: nil,
                    shellCommand: nil,
                    undoBatch: nil,
                    didMutateFilesystem: true
                )

            case .move(let from, let to):
                guard fm.fileExists(atPath: to.path) else {
                    return failure("Cannot undo: \(to.lastPathComponent) was moved or deleted.")
                }
                let sameParent = from.deletingLastPathComponent().standardizedFileURL.path
                    == to.deletingLastPathComponent().standardizedFileURL.path
                let isCaseOnly = sameParent
                    && from.lastPathComponent.caseInsensitiveCompare(to.lastPathComponent) == .orderedSame
                    && from.lastPathComponent != to.lastPathComponent
                guard isCaseOnly || !fm.fileExists(atPath: from.path) else {
                    return failure("Cannot undo: \(FileOperationParser.abbreviate(from)) already exists.")
                }
                try moveItemHandlingCaseOnly(from: to, to: from, fm: fm)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Undid move: restored \(from.lastPathComponent)",
                    detail: nil,
                    shellCommand: nil,
                    undoBatch: nil,
                    didMutateFilesystem: true
                )

            case .rename(let from, let to):
                guard fm.fileExists(atPath: to.path) else {
                    return failure("Cannot undo: \(to.lastPathComponent) was moved or deleted.")
                }
                let isCaseOnly = from.lastPathComponent.caseInsensitiveCompare(to.lastPathComponent) == .orderedSame
                if !isCaseOnly && fm.fileExists(atPath: from.path) {
                    return failure("Cannot undo: \(from.lastPathComponent) already exists.")
                }
                try moveItemHandlingCaseOnly(from: to, to: from, fm: fm)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Undid rename: restored \(from.lastPathComponent)",
                    detail: nil,
                    shellCommand: nil,
                    undoBatch: nil,
                    didMutateFilesystem: true
                )

            case .trash(let originalURL, let trashedURL):
                guard fm.fileExists(atPath: trashedURL.path) else {
                    return failure("Cannot undo automatically. Use Put Back in Finder's Trash.")
                }
                guard !fm.fileExists(atPath: originalURL.path) else {
                    return failure("Cannot undo: \(FileOperationParser.abbreviate(originalURL)) already exists.")
                }
                try fm.moveItem(at: trashedURL, to: originalURL)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Restored \(originalURL.lastPathComponent) from Trash",
                    detail: nil,
                    shellCommand: nil,
                    undoBatch: nil,
                    didMutateFilesystem: true
                )

            case .mkdir(let createdURL):
                guard fm.fileExists(atPath: createdURL.path) else {
                    return failure("Cannot undo: folder no longer exists.")
                }
                let contents = (try? fm.contentsOfDirectory(atPath: createdURL.path)) ?? []
                let meaningful = contents.filter { $0 != ".DS_Store" }
                guard meaningful.isEmpty else {
                    return failure("Cannot undo: \(createdURL.lastPathComponent)/ is not empty.")
                }
                var trashed: NSURL?
                try fm.trashItem(at: createdURL, resultingItemURL: &trashed)
                return FileOperationResult(
                    isSuccess: true,
                    summary: "Undid new folder: moved \(createdURL.lastPathComponent)/ to Trash",
                    detail: nil,
                    shellCommand: nil,
                    undoBatch: nil,
                    didMutateFilesystem: true
                )
            }
        } catch {
            return failure("Undo failed: \(error.localizedDescription)")
        }
    }

    private static func buildInfoReport(for url: URL) -> String {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isPackageKey, .fileSizeKey,
            .creationDateKey, .contentModificationDateKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        let isDir = values?.isDirectory ?? false
        let isPkg = values?.isPackage ?? false

        let kind = isPkg ? "Package / App" : (isDir ? "Folder" : "File")
        let sizeLine: String
        if isDir {
            let stats = computeDirectoryStats(at: url, maxItems: 5_000)
            let formatted = ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file)
            let itemLabel = stats.truncated ? "\(stats.items)+ items" : "\(stats.items) items"
            sizeLine = "\(formatted) (\(itemLabel))"
        } else {
            let bytes = Int64(values?.fileSize ?? 0)
            sizeLine = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let created = values?.creationDate.map { formatter.string(from: $0) } ?? "—"
        let modified = values?.contentModificationDate.map { formatter.string(from: $0) } ?? "—"

        return """
        Name:     \(url.lastPathComponent)\(isDir && !isPkg ? "/" : "")
        Type:     \(kind)
        Size:     \(sizeLine)
        Created:  \(created)
        Modified: \(modified)
        Path:     \(url.path)
        """
    }

    private static func computeDirectoryStats(at url: URL, maxItems: Int) -> (bytes: Int64, items: Int, truncated: Bool) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            return (0, 0, false)
        }

        var totalBytes: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > maxItems {
                return (totalBytes, maxItems, true)
            }
            if let v = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
               v.isDirectory != true,
               let size = v.fileSize {
                totalBytes += Int64(size)
            }
        }
        return (totalBytes, count, false)
    }

    private static func failure(_ message: String, command: String? = nil) -> FileOperationResult {
        FileOperationResult(
            isSuccess: false,
            summary: message,
            detail: nil,
            shellCommand: command,
            undoBatch: nil,
            didMutateFilesystem: false
        )
    }

    private static func moveItemHandlingCaseOnly(from src: URL, to dst: URL, fm: FileManager) throws {
        let sameParent = src.deletingLastPathComponent().standardizedFileURL.path
            == dst.deletingLastPathComponent().standardizedFileURL.path
        let isCaseOnly = sameParent
            && src.lastPathComponent.caseInsensitiveCompare(dst.lastPathComponent) == .orderedSame
            && src.lastPathComponent != dst.lastPathComponent

        if isCaseOnly {
            let tempURL = src.deletingLastPathComponent()
                .appendingPathComponent(".flintlet-rename-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: tempURL)
            do {
                try fm.moveItem(at: tempURL, to: dst)
            } catch {
                try? fm.moveItem(at: tempURL, to: src)
                throw error
            }
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }
}
