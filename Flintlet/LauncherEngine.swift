import AppKit
import Combine
import Foundation
import IOKit
import IOKit.ps
import Metal

// MARK: - Models & State

enum SettingsTab: String, CaseIterable, Identifiable {
    case models
    case hotkey

    var id: String { rawValue }

    var title: String {
        switch self {
        case .models: return "Models"
        case .hotkey: return "Shortcut"
        }
    }

    var systemImage: String {
        switch self {
        case .models: return "cpu"
        case .hotkey: return "command"
        }
    }
}

enum HeaderMenu: Equatable {
    case context
    case model
}

enum PanelMode: String, CaseIterable, Identifiable {
    case panel
    case pinned

    var id: String { rawValue }
}

enum FileDropSource: Hashable {
    case panel
    case textView
}

struct FileImportNotice: Equatable {
    let message: String
    let isError: Bool
    let offersAutomationSettings: Bool
}

struct ContextAppItem: Identifiable, Equatable {
    let name: String
    let bundleID: String

    var id: String { bundleID }
}

enum ManualAppContext: Equatable {
    case general
    case app(ContextAppItem)
}

struct QuickChip: Identifiable {
    let id = UUID()
    let title: String
    let prompt: String
    let isPrimary: Bool
}

private enum AppContextKind {
    case finder
    case terminal
    case code
    case browser
    case general
}

enum OllamaSetupState: Equatable {
    case checking
    case notInstalled
    case installing(log: String)
    case needsAdminLink
    case notRunning
    case noModels
    case pulling(model: String, status: String, progress: Double)
    case ready
    case error(message: String)
}

struct OllamaModelInfo: Identifiable, Decodable, Equatable {
    let name: String
    let size: Int64?
    let modifiedAt: String?

    var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case modifiedAt = "modified_at"
    }
}

nonisolated struct FileEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let url: URL
    let name: String
    let isDirectory: Bool
    let isShortcut: Bool
    let normalizedName: String
    let hiraganaName: String
    let romajiName: String
    let normalizedParent: String

    init(url: URL, name: String, isDirectory: Bool, isShortcut: Bool = false) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isShortcut = isShortcut

        let lower = name.lowercased().precomposedStringWithCanonicalMapping
        let hira = lower.applyingTransform(.hiraganaToKatakana, reverse: true) ?? lower
        let romaji = hira.applyingTransform(.latinToHiragana, reverse: true)?
            .applyingTransform(.stripDiacritics, reverse: false)?
            .lowercased() ?? lower

        self.normalizedName = lower
        self.hiraganaName = hira
        self.romajiName = romaji
        self.normalizedParent = url.deletingLastPathComponent().lastPathComponent.lowercased()
    }
}

// MARK: - Hardware Profile & Model Recommendations
nonisolated enum MacFormFactor: String, Equatable, Sendable {
    case macBook
    case iMac
    case macMini
    case macStudio
    case macPro
    case desktop

    var symbolName: String {
        switch self {
        case .macBook: return "macbook"
        case .iMac: return "desktopcomputer"
        case .macMini: return "macmini"
        case .macStudio: return "macstudio"
        case .macPro: return "macpro.gen3"
        case .desktop: return "desktopcomputer"
        }
    }

    var displayName: String {
        switch self {
        case .macBook: return "MacBook"
        case .iMac: return "iMac"
        case .macMini: return "Mac mini"
        case .macStudio: return "Mac Studio"
        case .macPro: return "Mac Pro"
        case .desktop: return "Mac Desktop"
        }
    }

    static func detect() -> MacFormFactor {
        // 1. Intel Mac は hw.model に "MacBookPro..." / "iMac..." 等がそのまま入る
        if let hwModel = sysctlHWModel(), let match = classify(hwModel) {
            return match
        }
        // 2. Apple Silicon は hw.model が "Mac14,x" 等になるため DeviceTree の product-name を読む
        if let productName = ioProductName(), let match = classify(productName) {
            return match
        }
        // 3. 万一取れない場合は内蔵バッテリーの有無（UPS は除外）でノート / デスクトップ判定
        return hasInternalBattery() ? .macBook : .desktop
    }

    private static func classify(_ raw: String) -> MacFormFactor? {
        let lower = raw.lowercased()
        if lower.contains("macbook") { return .macBook }
        if lower.contains("imac") { return .iMac }
        if lower.contains("macmini") || lower.contains("mac mini") { return .macMini }
        if lower.contains("macstudio") || lower.contains("mac studio") { return .macStudio }
        if lower.contains("macpro") || lower.contains("mac pro") { return .macPro }
        return nil
    }

    private static func sysctlHWModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        let model = String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? nil : model
    }

    private static func ioProductName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }

        guard let raw = IORegistryEntryCreateCFProperty(
            entry,
            "product-name" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }

        if let data = raw as? Data {
            let trimmed = data.prefix(while: { $0 != 0 })
            let str = String(decoding: trimmed, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private static func hasInternalBattery() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey] as? String,
                  type == kIOPSInternalBatteryType else {
                continue
            }
            return true
        }
        return false
    }
}

nonisolated struct MacHardwareProfile: Equatable, Sendable {
    let isAppleSilicon: Bool
    let physicalRAMBytes: UInt64
    let metalWorkingSetBytes: UInt64?
    let formFactor: MacFormFactor

    static func current() -> MacHardwareProfile {
        let isAS = detectAppleSilicon()
        let ram = ProcessInfo.processInfo.physicalMemory
        let workingSet: UInt64?
        if isAS, let device = MTLCreateSystemDefaultDevice(), device.recommendedMaxWorkingSetSize > 0 {
            workingSet = device.recommendedMaxWorkingSetSize
        } else {
            workingSet = nil
        }
        return MacHardwareProfile(
            isAppleSilicon: isAS,
            physicalRAMBytes: ram,
            metalWorkingSetBytes: workingSet,
            formFactor: MacFormFactor.detect()
        )
    }
    /// Apple Silicon では Metal 上限（iogpu.wired_limit_mb 変更も反映）を基準にし、OS 用の最低 2.5 GB を確保
    var usableModelCeilingBytes: UInt64 {
        if isAppleSilicon {
            let baseLimit = metalWorkingSetBytes ?? UInt64(Double(physicalRAMBytes) * 0.65)
            let osReserve: UInt64 = 2_500_000_000
            let ramCap = physicalRAMBytes > osReserve
                ? (physicalRAMBytes - osReserve)
                : (physicalRAMBytes / 2)
            return min(baseLimit, ramCap)
        } else {
            return UInt64(Double(physicalRAMBytes) * 0.55)
        }
    }

    var comfortBudgetBytes: UInt64 {
        if isAppleSilicon {
            return UInt64(Double(usableModelCeilingBytes) * 0.62)
        } else {
            // Intel は CPU 推論のため、ランチャー用途の快適枠を ~2.6 GB までに抑える
            return min(UInt64(Double(physicalRAMBytes) * 0.40), 2_600_000_000)
        }
    }

    var tightBudgetBytes: UInt64 {
        if isAppleSilicon {
            return UInt64(Double(usableModelCeilingBytes) * 0.80)
        } else {
            return usableModelCeilingBytes
        }
    }

    var summaryTitle: String {
        let arch = isAppleSilicon ? "Apple Silicon" : "Intel"
        let ramText = Self.formatBinaryGB(physicalRAMBytes)
        if isAppleSilicon {
            let limitBytes = metalWorkingSetBytes ?? UInt64(Double(physicalRAMBytes) * 0.65)
            let suffix = metalWorkingSetBytes != nil ? "Metal limit" : "est. limit"
            return "\(arch) · \(ramText) RAM · \(Self.formatBinaryGB(limitBytes)) \(suffix)"
        }
        return "\(arch) · \(ramText) RAM · CPU only"
    }

    var budgetHint: String {
        let comfort = Self.formatDecimalGB(comfortBudgetBytes)
        return isAppleSilicon ? "Comfort ≤ \(comfort)" : "Snappy ≤ \(comfort)"
    }

    var hasHeadroomBeyondCatalog: Bool {
        isAppleSilicon && comfortBudgetBytes >= 11_000_000_000
    }

    static func formatBinaryGB(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824.0
        if abs(gib.rounded() - gib) < 0.05 {
            return "\(Int(gib.rounded())) GB"
        }
        return String(format: "%.1f GB", gib)
    }

    static func formatDecimalGB(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private static func detectAppleSilicon() -> Bool {
        #if arch(arm64)
        return true
        #else
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 {
            return value == 1
        }
        return false
        #endif
    }
}

nonisolated enum ModelRole: String, Sendable {
    case general = "General"
    case code = "Code"
}

nonisolated enum ModelFitTier: String, Equatable, Sendable {
    case comfortable
    case tight
    case tooLarge
    case slowCPU

    var compactBadgeText: String? {
        switch self {
        case .comfortable: return nil
        case .tight: return "Tight"
        case .tooLarge: return "Heavy"
        case .slowCPU: return "CPU"
        }
    }

    var description: String {
        switch self {
        case .comfortable: return "Comfortable fit for this Mac."
        case .tight: return "Tight fit — may slow down multitasking or long contexts."
        case .tooLarge: return "Exceeds recommended memory headroom — expect heavy swap or slowdowns."
        case .slowCPU: return "Fits in RAM, but runs on CPU only (slow on Intel)."
        }
    }
}

nonisolated struct QuickPullModelSpec: Identifiable, Equatable, Sendable {
    let tag: String
    /// Ollama ライブラリ目安サイズ（10進 GB）
    let appleSiliconSizeGB: Double
    let intelSizeGB: Double
    let role: ModelRole
    let qualityRank: Int
    let generalNote: String?
    let appleSiliconOnlyNote: String?

    var id: String { tag }

    func estimatedSizeGB(isAppleSilicon: Bool) -> Double {
        isAppleSilicon ? appleSiliconSizeGB : intelSizeGB
    }

    func estimatedBytes(isAppleSilicon: Bool) -> UInt64 {
        UInt64((estimatedSizeGB(isAppleSilicon: isAppleSilicon) * 1_000_000_000.0).rounded())
    }

    func formattedSize(isAppleSilicon: Bool) -> String {
        let gb = estimatedSizeGB(isAppleSilicon: isAppleSilicon)
        if gb < 1.0 {
            return "\(Int((gb * 1000).rounded())) MB"
        }
        return String(format: "%.1f GB", gb)
    }

    func displayNote(isAppleSilicon: Bool) -> String? {
        if isAppleSilicon, let appleSiliconOnlyNote {
            return appleSiliconOnlyNote
        }
        return generalNote
    }

    static let catalog: [QuickPullModelSpec] = [
        QuickPullModelSpec(tag: "deepseek-coder:1.3b", appleSiliconSizeGB: 0.78, intelSizeGB: 0.78, role: .code, qualityRank: 1, generalNote: "Ultra-light", appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "qwen2.5-coder:1.5b", appleSiliconSizeGB: 0.99, intelSizeGB: 0.99, role: .code, qualityRank: 2, generalNote: "Light coder", appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "qwen2.5-coder:3b", appleSiliconSizeGB: 1.9, intelSizeGB: 1.9, role: .code, qualityRank: 3, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "granite4.2:3b", appleSiliconSizeGB: 2.2, intelSizeGB: 2.2, role: .general, qualityRank: 2, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "phi4-mini", appleSiliconSizeGB: 2.5, intelSizeGB: 2.5, role: .general, qualityRank: 1, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "qwen3.5:2b", appleSiliconSizeGB: 3.1, intelSizeGB: 2.7, role: .general, qualityRank: 3, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "qwen3.5:4b", appleSiliconSizeGB: 4.0, intelSizeGB: 3.3, role: .general, qualityRank: 4, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "qwen2.5-coder:7b", appleSiliconSizeGB: 4.7, intelSizeGB: 4.7, role: .code, qualityRank: 4, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "granite4.2:8b", appleSiliconSizeGB: 5.3, intelSizeGB: 5.3, role: .general, qualityRank: 5, generalNote: nil, appleSiliconOnlyNote: nil),
        QuickPullModelSpec(tag: "gemma4:e2b", appleSiliconSizeGB: 7.5, intelSizeGB: 4.6, role: .general, qualityRank: 4, generalNote: nil, appleSiliconOnlyNote: "MLX build"),
        QuickPullModelSpec(tag: "gemma4", appleSiliconSizeGB: 9.5, intelSizeGB: 6.6, role: .general, qualityRank: 6, generalNote: "= e4b", appleSiliconOnlyNote: "= e4b · MLX"),
        QuickPullModelSpec(tag: "qwen3.5:9b-mtp-q4_K_M", appleSiliconSizeGB: 9.0, intelSizeGB: 9.0, role: .general, qualityRank: 7, generalNote: "MTP draft", appleSiliconOnlyNote: nil)
    ]
}

nonisolated struct QuickPullEvaluation: Identifiable, Equatable, Sendable {
    let spec: QuickPullModelSpec
    let estimatedBytes: UInt64
    let fit: ModelFitTier
    let formattedSize: String
    let detailNote: String?

    var id: String { spec.id }

    func tooltip(isAppleSilicon: Bool) -> String {
        let runtime = isAppleSilicon ? "Apple Silicon" : "Intel"
        let notePart = detailNote.map { " (\($0))" } ?? ""
        return "\(spec.tag)\(notePart) · ~\(formattedSize) on \(runtime) · \(spec.role.rawValue). \(fit.description)"
    }
}

nonisolated struct ModelRecommendations: Equatable, Sendable {
    struct Slot: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let evaluation: QuickPullEvaluation
    }

    let standard: QuickPullEvaluation
    let code: QuickPullEvaluation?
    let larger: QuickPullEvaluation?

    var slots: [Slot] {
        var result: [Slot] = [
            Slot(id: "standard", label: "Recommended", evaluation: standard)
        ]
        if let code {
            result.append(Slot(id: "code", label: "Code", evaluation: code))
        }
        if let larger {
            let label: String
            switch larger.fit {
            case .tight: label = "Larger (Tight)"
            case .slowCPU: label = "Larger (CPU)"
            default: label = "Alt Large"
            }
            result.append(Slot(id: "larger", label: label, evaluation: larger))
        }
        return result
    }
}

nonisolated enum ModelAdvisor {
    static func evaluate(hardware: MacHardwareProfile) -> [QuickPullEvaluation] {
        let isAS = hardware.isAppleSilicon
        let comfort = hardware.comfortBudgetBytes
        let tight = hardware.tightBudgetBytes

        return QuickPullModelSpec.catalog
            .map { spec in
                let bytes = spec.estimatedBytes(isAppleSilicon: isAS)
                let fit: ModelFitTier
                if bytes <= comfort {
                    fit = .comfortable
                } else if bytes <= tight {
                    fit = isAS ? .tight : .slowCPU
                } else {
                    fit = .tooLarge
                }
                return QuickPullEvaluation(
                    spec: spec,
                    estimatedBytes: bytes,
                    fit: fit,
                    formattedSize: spec.formattedSize(isAppleSilicon: isAS),
                    detailNote: spec.displayNote(isAppleSilicon: isAS)
                )
            }
            .sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes < rhs.estimatedBytes
                }
                return lhs.spec.tag < rhs.spec.tag
            }
    }

    static func recommend(
        from evaluations: [QuickPullEvaluation],
        hardware: MacHardwareProfile
    ) -> ModelRecommendations {
        let generalCandidates = evaluations.filter { $0.spec.role == .general }
        let codeCandidates = evaluations.filter { $0.spec.role == .code }

        let fallback = evaluations.first ?? QuickPullEvaluation(
            spec: QuickPullModelSpec.catalog[0],
            estimatedBytes: QuickPullModelSpec.catalog[0].estimatedBytes(isAppleSilicon: hardware.isAppleSilicon),
            fit: .comfortable,
            formattedSize: QuickPullModelSpec.catalog[0].formattedSize(isAppleSilicon: hardware.isAppleSilicon),
            detailNote: QuickPullModelSpec.catalog[0].displayNote(isAppleSilicon: hardware.isAppleSilicon)
        )

        let standard = generalCandidates
            .filter { $0.fit == .comfortable }
            .max(by: { lhs, rhs in
                if lhs.spec.qualityRank != rhs.spec.qualityRank {
                    return lhs.spec.qualityRank < rhs.spec.qualityRank
                }
                return lhs.estimatedBytes > rhs.estimatedBytes
            }) ?? fallback

        let rawCode = codeCandidates
            .filter { $0.fit == .comfortable }
            .max(by: { lhs, rhs in
                if lhs.spec.qualityRank != rhs.spec.qualityRank {
                    return lhs.spec.qualityRank < rhs.spec.qualityRank
                }
                return lhs.estimatedBytes > rhs.estimatedBytes
            }) ?? codeCandidates.first

        let code = (rawCode?.spec.tag == standard.spec.tag) ? nil : rawCode

        let larger: QuickPullEvaluation?
        if hardware.isAppleSilicon {
            larger = evaluations
                .filter {
                    $0.spec.tag != standard.spec.tag
                        && $0.spec.tag != code?.spec.tag
                        && ($0.fit == .comfortable || $0.fit == .tight)
                        && $0.estimatedBytes > standard.estimatedBytes
                }
                .max(by: { lhs, rhs in
                    if lhs.spec.qualityRank != rhs.spec.qualityRank {
                        return lhs.spec.qualityRank < rhs.spec.qualityRank
                    }
                    return lhs.estimatedBytes < rhs.estimatedBytes
                })
        } else {
            // Intel CPU では 9B 級を一気に推さず、~4 GB 以下で標準より上位の実用モデルを提案
            larger = generalCandidates
                .filter {
                    $0.spec.tag != standard.spec.tag
                        && $0.fit != .tooLarge
                        && $0.spec.qualityRank > standard.spec.qualityRank
                        && $0.estimatedBytes <= 4_000_000_000
                }
                .max(by: { lhs, rhs in
                    if lhs.spec.qualityRank != rhs.spec.qualityRank {
                        return lhs.spec.qualityRank < rhs.spec.qualityRank
                    }
                    return lhs.estimatedBytes > rhs.estimatedBytes
                })
        }

        return ModelRecommendations(standard: standard, code: code, larger: larger)
    }
}
// MARK: - Engine

@MainActor
final class LauncherEngine: ObservableObject {
    @Published var prompt: String = ""
    @Published var responseText: String = ""
    @Published var statusText: String = ""
    @Published var isLoading: Bool = false
    @Published var isShowingSettings: Bool = false
    @Published var selectedSettingsTab: SettingsTab = .models
    @Published var openHeaderMenu: HeaderMenu? = nil

    @Published var availableModels: [OllamaModelInfo] = []
    @Published var selectedModel: String = "" {
        didSet {
            guard !selectedModel.isEmpty else { return }
            UserDefaults.standard.set(selectedModel, forKey: Self.selectedModelKey)
        }
    }
    @Published var deletingModel: String? = nil
    @Published var modelActionStatus: String = ""
    @Published var modelActionIsError: Bool = false

    @Published var enableThinking: Bool = false
    @Published var focusTrigger: Int = 0
    @Published var promptInputHeight: CGFloat = 20
    @Published private(set) var promptUndoResetTrigger: Int = 0
    @Published var isResponseCopied: Bool = false

    // File Operations Fast Path (Tier 1 + Batch + && Chaining)
    @Published var isFileOpsMode: Bool = false
    @Published private(set) var fileOperationPlan: FileOperationPlan = .idle
    @Published var fileOperationResult: FileOperationResult? = nil
    @Published private(set) var lastFileUndoBatch: FileOperationBatchUndo? = nil
    @Published private(set) var isExecutingFileOperation: Bool = false
    @Published var isFileCommandCopied: Bool = false

    @Published var setupState: OllamaSetupState = .checking
    @Published var customModelTag: String = ""

    @Published var targetAppName: String = ""
    @Published var targetBundleID: String = ""
    @Published var manualAppContext: ManualAppContext? = nil
    @Published var runningApps: [ContextAppItem] = []

    @Published var isShowingFileQuery: Bool = false
    @Published var fileSuggestions: [FileEntry] = []
    @Published var selectedFileIndex: Int = 0
    @Published var hasNavigatedFileSuggestions: Bool = false

    @Published var panelMode: PanelMode = .panel
    @Published private(set) var isFilePickerOpen: Bool = false
    @Published private(set) var isImportingFinderSelection: Bool = false
    @Published private(set) var isDropTargeted: Bool = false
    @Published private(set) var fileImportNotice: FileImportNotice? = nil
    @Published private(set) var footerNotice: FileImportNotice? = nil
    @Published private(set) var bringToKeyTrigger: Int = 0

    var onRequestOpenFilePicker: (() -> Void)?

    let hardwareProfile: MacHardwareProfile
    let quickPullEvaluations: [QuickPullEvaluation]
    let modelRecommendations: ModelRecommendations

    var defaultModelTag: String {
        modelRecommendations.standard.spec.tag
    }

    var quickPullModels: [String] {
        quickPullEvaluations.map(\.spec.tag)
    }

    let contextPresets: [ContextAppItem] = [
        ContextAppItem(name: "Terminal", bundleID: "com.apple.Terminal"),
        ContextAppItem(name: "Safari", bundleID: "com.apple.Safari"),
        ContextAppItem(name: "VS Code", bundleID: "com.microsoft.VSCode")
    ]

    private static let selectedModelKey = "flintlet.selectedModel"
    private let ollamaBaseURL = URL(string: "http://127.0.0.1:11434")!

    private var indexedEntries: [FileEntry] = []
    private var spotlightResults: [FileEntry] = []
    private var spotlightTask: Task<Void, Never>?
    private var suppressedPrompt: String?
    private var lastSearchKey: String?
    private var currentRequestTask: Task<Void, Never>?
    private var requestGeneration: UInt64 = 0
    private var healthMonitorTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    private var fileCommandCopyTask: Task<Void, Never>?
    private var lastExecutedFilePrompt: String?
    private var cachedDirectoryURL: URL?
    private var cachedDirectoryEntries: [FileEntry] = []
    private var activeDropSources = Set<FileDropSource>()
    private var dropExitTask: Task<Void, Never>?
    private var footerNoticeTask: Task<Void, Never>?

    var selectedFileOperation: FileOperationKind? {
        FileOperationParser.detectActiveOperation(in: prompt)
    }

    var readyFileOperationPlan: FileOperationBatchPlan? {
        if case .ready(let batch) = fileOperationPlan {
            return batch
        }
        return nil
    }

    var canRunCurrentFileOperation: Bool {
        !isExecutingFileOperation && readyFileOperationPlan != nil
    }

    var currentFileShellCommand: String? {
        if let cmd = fileOperationResult?.shellCommand, !cmd.isEmpty {
            return cmd
        }
        if let cmd = readyFileOperationPlan?.shellCommand, !cmd.isEmpty {
            return cmd
        }
        return nil
    }

    var layoutDidChange: AnyPublisher<Void, Never> {
        func onChange<T: Equatable>(_ publisher: Published<T>.Publisher) -> AnyPublisher<Void, Never> {
            publisher.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        }

        let fileSuggestionsCount: AnyPublisher<Void, Never> = $fileSuggestions
            .map(\.count)
            .removeDuplicates()
            .map { _ in () }
            .eraseToAnyPublisher()
        let availableModelsCount: AnyPublisher<Void, Never> = $availableModels
            .map(\.count)
            .removeDuplicates()
            .map { _ in () }
            .eraseToAnyPublisher()
        let responseTextChanged: AnyPublisher<Void, Never> = $responseText
            .map { _ in () }
            .eraseToAnyPublisher()

        let publishers: [AnyPublisher<Void, Never>] = [
            onChange($isShowingSettings),
            onChange($selectedSettingsTab),
            onChange($openHeaderMenu),
            onChange($runningApps),
            onChange($isFileOpsMode),
            onChange($promptInputHeight),
            onChange($isShowingFileQuery),
            fileSuggestionsCount,
            onChange($fileOperationPlan),
            onChange($fileOperationResult),
            onChange($lastFileUndoBatch),
            onChange($isExecutingFileOperation),
            responseTextChanged,
            onChange($statusText),
            onChange($isLoading),
            onChange($setupState),
            availableModelsCount,
            onChange($deletingModel),
            onChange($fileImportNotice),
            onChange($modelActionStatus)
        ]

        return Publishers.MergeMany(publishers).eraseToAnyPublisher()
    }

    var shouldShowSetupCard: Bool {
        if isShowingSettings { return false }
        switch setupState {
        case .ready: return false
        default: return true
        }
    }

    var shouldKeepPanelVisible: Bool {
        if panelMode == .pinned || isFilePickerOpen || isImportingFinderSelection { return true }
        if deletingModel != nil { return true }
        switch setupState {
        case .installing, .needsAdminLink, .pulling: return true
        default: return false
        }
    }

    var canToggleSettings: Bool {
        deletingModel == nil
    }

    var contextDisplayName: String {
        switch manualAppContext {
        case .general:
            return "General"
        case .app(let app):
            return app.name
        case nil:
            return targetAppName.isEmpty ? "General" : targetAppName
        }
    }
    
    private static let finderBundleIDs: Set<String> = [
        "com.apple.finder"
    ]

    private static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable"
    ]

    private static let codeBundleIDs: Set<String> = [
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode"
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome"
    ]

    private var currentContextKind: AppContextKind {
        let ctx = effectivePromptContext()
        if let bundleID = ctx.bundleID {
            if Self.finderBundleIDs.contains(bundleID) { return .finder }
            if Self.terminalBundleIDs.contains(bundleID) { return .terminal }
            if Self.codeBundleIDs.contains(bundleID) { return .code }
            if Self.browserBundleIDs.contains(bundleID) { return .browser }
        }
            
        let lower = ctx.displayName.lowercased()
        if lower.contains("finder") || lower.contains("ファインダー") {
            return .finder
        } else if lower.contains("terminal") || lower.contains("ターミナル") || lower.contains("iterm") || lower.contains("warp") {
            return .terminal
        } else if lower.contains("xcode") || lower.contains("vs code") || lower.contains("visual studio code") {
            return .code
        } else if lower.contains("safari") || lower.contains("chrome") || lower.contains("browser") {
            return .browser
        } else {
            return .general
        }
    }

    var isGeneralContext: Bool {
        effectivePromptContext().bundleID == nil
    }
    
    private static let dryRunChipPrompt = "Convert this into a safe dry-run preview command (no changes made): "
        private static let explainErrorChipPrompt = "Using only what is shown, explain this error and what to check first: "
        private static let summarizeChipPrompt = "Summarize concisely: "
        private static let rewritePolitelyChipPrompt = "Rewrite more politely and professionally, keeping the original meaning: "
        private static let shellScriptChipPrompt = "Write a safe macOS bash script (quoted paths, no destructive delete commands) for: "

    var quickChips: [QuickChip] {
        switch currentContextKind {
        case .finder:
            return [
                QuickChip(title: "Organize by extension", prompt: "Output a safe bash script (quoted paths, mv -n) to sort files in this folder by extension: ", isPrimary: true),
                QuickChip(title: "Find largest files", prompt: "Output a macOS bash command to list the 15 largest files in: ", isPrimary: true),
                QuickChip(title: "Batch rename (dry-run)", prompt: "Output a safe bash dry-run command (echo only, no rename) to preview renaming files matching: ", isPrimary: false),
                QuickChip(title: "Summarize", prompt: Self.summarizeChipPrompt, isPrimary: false),
                QuickChip(title: "Explain error", prompt: Self.explainErrorChipPrompt, isPrimary: false),
                QuickChip(title: "Rewrite politely", prompt: Self.rewritePolitelyChipPrompt, isPrimary: false),
                QuickChip(title: "Shell script", prompt: Self.shellScriptChipPrompt, isPrimary: false),
                QuickChip(title: "Dry-run", prompt: Self.dryRunChipPrompt, isPrimary: false)
            ]
        case .terminal:
            return [
                QuickChip(title: "Dry-run", prompt: Self.dryRunChipPrompt, isPrimary: true),
                QuickChip(title: "Explain log", prompt: "From this error/log only, state what failed and the first thing to check (do not guess): ", isPrimary: true),
                QuickChip(title: "Archive old files", prompt: "Output a safe bash command to archive files older than 30 days (dry-run first) in: ", isPrimary: true),
                QuickChip(title: "Check disk usage", prompt: "Output a macOS bash command to show largest folders in: ", isPrimary: false),
                QuickChip(title: "Explain error", prompt: Self.explainErrorChipPrompt, isPrimary: false),
                QuickChip(title: "Rewrite politely", prompt: Self.rewritePolitelyChipPrompt, isPrimary: false),
                QuickChip(title: "Shell script", prompt: Self.shellScriptChipPrompt, isPrimary: false)
            ]
        case .code:
            return [
                QuickChip(title: "Explain compiler error", prompt: "Explain this compiler error concisely and suggest a fix only if the cause is visible: ", isPrimary: true),
                QuickChip(title: "Refactor snippet", prompt: "Refactor this code cleanly and concisely, keeping behavior unchanged: ", isPrimary: true),
                QuickChip(title: "Write unit test", prompt: "Write a clean unit test for this code: ", isPrimary: false),
                QuickChip(title: "Summarize", prompt: Self.summarizeChipPrompt, isPrimary: false),
                QuickChip(title: "Explain error", prompt: Self.explainErrorChipPrompt, isPrimary: false),
                QuickChip(title: "Rewrite politely", prompt: Self.rewritePolitelyChipPrompt, isPrimary: false),
                QuickChip(title: "Shell script", prompt: Self.shellScriptChipPrompt, isPrimary: false)
            ]
        case .browser:
            return [
                QuickChip(title: "Summarize (3 bullets)", prompt: "Summarize in 3 concise bullets: ", isPrimary: true),
                QuickChip(title: "Key takeaways", prompt: "Extract key takeaways and action items from: ", isPrimary: true),
                QuickChip(title: "Summarize", prompt: Self.summarizeChipPrompt, isPrimary: false),
                QuickChip(title: "Explain error", prompt: Self.explainErrorChipPrompt, isPrimary: false),
                QuickChip(title: "Rewrite politely", prompt: Self.rewritePolitelyChipPrompt, isPrimary: false),
                QuickChip(title: "Shell script", prompt: Self.shellScriptChipPrompt, isPrimary: false),
                QuickChip(title: "Dry-run", prompt: Self.dryRunChipPrompt, isPrimary: false)
            ]
        case .general:
            return [
                QuickChip(title: "Summarize", prompt: Self.summarizeChipPrompt, isPrimary: true),
                QuickChip(title: "Explain error", prompt: Self.explainErrorChipPrompt, isPrimary: true),
                QuickChip(title: "Shell script", prompt: Self.shellScriptChipPrompt, isPrimary: false),
                QuickChip(title: "Dry-run", prompt: Self.dryRunChipPrompt, isPrimary: false),
                QuickChip(title: "Rewrite clearly", prompt: "Rewrite clearly and concisely: ", isPrimary: false),
                QuickChip(title: "Rewrite politely", prompt: Self.rewritePolitelyChipPrompt, isPrimary: false),
                QuickChip(title: "Next steps", prompt: "List concrete next steps for: ", isPrimary: false)
            ]
        }
    }
    init() {
        let profile = MacHardwareProfile.current()
        let evaluations = ModelAdvisor.evaluate(hardware: profile)
        self.hardwareProfile = profile
        self.quickPullEvaluations = evaluations
        self.modelRecommendations = ModelAdvisor.recommend(from: evaluations, hardware: profile)
        
        selectedModel = UserDefaults.standard.string(forKey: Self.selectedModelKey) ?? ""
        
        indexCommonFolders()
        refreshAutoContextFromFrontmost()
        refreshRunningApps()
        startOllamaHealthMonitor()
        
        Task {
            await checkAndStartOllama()
        }
    }

    deinit {
        healthMonitorTask?.cancel()
        spotlightTask?.cancel()
        currentRequestTask?.cancel()
        copyFeedbackTask?.cancel()
        fileCommandCopyTask?.cancel()
        dropExitTask?.cancel()
        footerNoticeTask?.cancel()
    }

    // MARK: - Header Menus (Flat Floating Dropdowns)

    func toggleHeaderMenu(_ menu: HeaderMenu) {
        guard canToggleSettings else { return }
        if isShowingSettings {
            isShowingSettings = false
            dismissSetupIfModelsAvailable()
        }
        clearFileSuggestions()
        if openHeaderMenu == menu {
            openHeaderMenu = nil
        } else {
            if menu == .context {
                refreshAutoContextFromFrontmost()
                refreshRunningApps()
            }
            openHeaderMenu = menu
        }
    }

    func closeHeaderMenu() {
        openHeaderMenu = nil
    }

    // MARK: - File Operations Fast Path Controls

    func toggleFileOpsMode() {
        guard deletingModel == nil, !isExecutingFileOperation else { return }
        openHeaderMenu = nil
        if isShowingSettings {
            isShowingSettings = false
            dismissSetupIfModelsAvailable()
        }
        isFileOpsMode.toggle()
        if isFileOpsMode {
            refreshFileOperationPlan()
        } else {
            fileOperationPlan = .idle
            fileOperationResult = nil
            lastExecutedFilePrompt = nil
        }
        focusTrigger += 1
    }

    func exitFileOpsModeAndAskAI() {
        openHeaderMenu = nil
        isFileOpsMode = false
        fileOperationPlan = .idle
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
        if !selectedModel.isEmpty && !isLoading && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sendToOllama()
        } else {
            focusTrigger += 1
        }
    }

    func applyFileOperationChip(_ op: FileOperationKind) {
        openHeaderMenu = nil
        if !isFileOpsMode {
            isFileOpsMode = true
        }
        let updated = FileOperationParser.replaceActiveVerb(in: prompt, with: op)
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
        suppressedPrompt = nil
        prompt = updated
        refreshFileOperationPlan()
        focusTrigger += 1
    }

    func appendToDestinationToken() {
        let trimmedEnd = prompt.trimmingCharacters(in: .whitespaces)
        let lower = trimmedEnd.lowercased()
        let hasTrailingSeparator = lower == "to"
            || lower.hasSuffix(" to")
            || trimmedEnd == "->"
            || trimmedEnd.hasSuffix(" ->")
            || trimmedEnd == "→"
            || trimmedEnd.hasSuffix(" →")
        let suffix = hasTrailingSeparator ? " @" : " to @"
        prompt = trimmedEnd + suffix
        updateFileSuggestions()
        refreshFileOperationPlan()
        focusTrigger += 1
    }

    func appendChainSeparator() {
        let trimmedEnd = prompt.trimmingCharacters(in: .whitespaces)
        guard !trimmedEnd.isEmpty else { return }
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
        suppressedPrompt = nil
        prompt = trimmedEnd.hasSuffix("&&") ? trimmedEnd + " " : trimmedEnd + " && "
        refreshFileOperationPlan()
        focusTrigger += 1
    }

    func switchMoveToCopy(atSegmentIndex index: Int) {
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
        let updated = FileOperationParser.replaceMoveWithCopy(in: prompt, segmentIndex: index)
        suppressedPrompt = updated
        prompt = updated
        refreshFileOperationPlan()
        focusTrigger += 1
    }

    func useTrashInstead(for urls: [URL], atSegmentIndex segmentIndex: Int?) {
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
        let formatted = urls.map { url -> String in
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return FileOperationParser.formatPromptPath(url, isDirectory: exists && isDir.boolValue)
        }
        let replacement = "trash " + formatted.joined(separator: " ")
        let updated = FileOperationParser.replaceSegment(in: prompt, at: segmentIndex, with: replacement)
        suppressedPrompt = updated
        prompt = updated
        clearFileSuggestions()
        refreshFileOperationPlan()
        focusTrigger += 1
    }

    func clearFileOperationResult() {
        fileOperationResult = nil
        lastExecutedFilePrompt = nil
    }

    func clearPrompt() {
        fileImportNotice = nil
        footerNotice = nil
        openHeaderMenu = nil
        suppressedPrompt = nil
        if let textView = NSApp.keyWindow?.firstResponder as? TokenPromptTextView,
           textView.hasMarkedText() {
            textView.inputContext?.discardMarkedText()
            textView.unmarkText()
        }
        prompt = ""
        clearFileSuggestions()
        if isFileOpsMode {
            fileOperationResult = nil
            lastExecutedFilePrompt = nil
            fileOperationPlan = .idle
        }
        focusTrigger += 1
    }

    func refreshFileOperationPlan() {
        guard isFileOpsMode else {
            fileOperationPlan = .idle
            return
        }
        if let lastExecutedFilePrompt, prompt != lastExecutedFilePrompt {
            fileOperationResult = nil
            self.lastExecutedFilePrompt = nil
        }
        fileOperationPlan = FileOperationParser.parse(prompt)
    }

    func executeCurrentFileOperation() {
        guard !isExecutingFileOperation, case .ready(let batch) = fileOperationPlan else { return }
        let executedPrompt = prompt
        openHeaderMenu = nil
        clearFileSuggestions()
        isExecutingFileOperation = true
        fileOperationResult = nil
        isFileCommandCopied = false

        Task { [weak self] in
            let result = await FileOperationExecutor.execute(batch)
            guard let self else { return }
            self.isExecutingFileOperation = false
            self.fileOperationResult = result
            if let undo = result.undoBatch {
                self.lastFileUndoBatch = undo
            }
            if result.didMutateFilesystem {
                self.cachedDirectoryURL = nil
                self.cachedDirectoryEntries = []
                self.indexCommonFolders()
                if result.isSuccess && self.prompt == executedPrompt {
                    self.lastExecutedFilePrompt = ""
                    self.suppressedPrompt = ""
                    self.promptUndoResetTrigger &+= 1
                    self.prompt = ""
                    self.fileOperationPlan = .idle
                } else {
                    self.refreshFileOperationPlan()
                }
            } else if self.prompt == executedPrompt {
                self.lastExecutedFilePrompt = self.prompt
            }
        }
    }

    func undoLastFileOperation() {
        guard !isExecutingFileOperation, let batch = lastFileUndoBatch else { return }
        isExecutingFileOperation = true
        fileOperationResult = nil

        Task { [weak self] in
            let result = await FileOperationExecutor.undo(batch)
            guard let self else { return }
            self.isExecutingFileOperation = false
            self.fileOperationResult = result
            self.lastFileUndoBatch = result.undoBatch
            if result.didMutateFilesystem {
                self.cachedDirectoryURL = nil
                self.cachedDirectoryEntries = []
                self.indexCommonFolders()
                self.refreshFileOperationPlan()
            }
        }
    }

    @discardableResult
    func copyCurrentFileCommand() -> Bool {
        guard let command = currentFileShellCommand else { return false }
        copyToClipboard(command)
        isFileCommandCopied = true
        fileCommandCopyTask?.cancel()
        fileCommandCopyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.isFileCommandCopied = false
        }
        return true
    }

    // MARK: - Panel Settings Navigation

    func openSettings(tab: SettingsTab = .models) {
        resetFileDropTarget()
        openHeaderMenu = nil
        selectedSettingsTab = tab
        if !isShowingSettings {
            isShowingSettings = true
        }
        if tab == .models {
            Task { await refreshModels() }
        }
    }

    func closeSettings(shouldRefocus: Bool = true) {
        guard deletingModel == nil else { return }
        isShowingSettings = false
        dismissSetupIfModelsAvailable()
        if shouldRefocus {
            focusTrigger += 1
        }
    }

    func dismissSetupIfModelsAvailable() {
        if !availableModels.isEmpty {
            setupState = .ready
        }
    }

    func toggleSettings(defaultTab: SettingsTab = .models) {
        guard canToggleSettings else { return }
        if isShowingSettings {
            closeSettings()
        } else {
            openSettings(tab: defaultTab)
        }
    }

    // MARK: - Context Detection (v0.1.0 Auto / General / Running Apps / Presets)

    func refreshAutoContextFromFrontmost() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else {
            return
        }
        targetBundleID = bundleID
        targetAppName = app.localizedName ?? ""
    }

    func refreshRunningApps() {
        let selfBundleID = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var items: [ContextAppItem] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  let bundleID = app.bundleIdentifier,
                  bundleID != selfBundleID,
                  let name = app.localizedName,
                  !name.isEmpty else {
                continue
            }
            if seen.insert(bundleID).inserted {
                items.append(ContextAppItem(name: name, bundleID: bundleID))
            }
        }

        items.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if runningApps != items {
            runningApps = items
        }
    }

    func selectAutoContext() {
        manualAppContext = nil
        refreshAutoContextFromFrontmost()
    }

    func selectGeneralContext() {
        manualAppContext = .general
    }

    func selectContextApp(_ app: ContextAppItem) {
        manualAppContext = .app(app)
    }

    // MARK: - Ollama Auto-Detection, Install & Pull

    private func startOllamaHealthMonitor() {
        healthMonitorTask?.cancel()
        healthMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { break }
                if case .ready = self.setupState, !self.isLoading, self.deletingModel == nil {
                    let alive = await self.isOllamaReachable()
                    if !alive {
                        self.setupState = .notRunning
                    }
                }
            }
        }
    }

    private func findOllamaExecutable() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama"
        ]
        for path in candidates {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private func findBrewExecutable() -> String? {
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private func isOllamaAppInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/Ollama.app")
    }

    private func isOllamaReachable() async -> Bool {
        let url = ollamaBaseURL.appendingPathComponent("api/tags")
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func checkAndStartOllama() async {
        setupState = .checking
        modelActionStatus = ""
        modelActionIsError = false

        if await isOllamaReachable() {
            await refreshModels()
            return
        }

        if findOllamaExecutable() != nil || isOllamaAppInstalled() {
            await startOllama()
            return
        }

        setupState = .notInstalled
    }

    func installOllama() {
        setupState = .installing(log: "Preparing Ollama installation…")

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            if let brewPath = await self.findBrewExecutable() {
                await MainActor.run {
                    self.setupState = .installing(log: "Installing via Homebrew (brew install --cask ollama)…")
                }

                let ok = await self.runProcess(executable: brewPath, arguments: ["install", "--cask", "ollama"]) { line in
                    Task { @MainActor [weak self] in
                        guard let self, case .installing = self.setupState else { return }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            self.setupState = .installing(log: trimmed)
                        }
                    }
                }

                if ok {
                    await self.launchOllamaAfterInstall()
                    return
                }
            }

            await MainActor.run {
                self.setupState = .installing(log: "Downloading official Ollama.app…")
            }

            let zipURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Ollama-darwin.zip")
            try? FileManager.default.removeItem(at: zipURL)

            guard let downloadURL = URL(string: "https://ollama.com/download/Ollama-darwin.zip") else {
                await MainActor.run { self.setupState = .error(message: "Invalid download URL.") }
                return
            }

            do {
                let (tempFile, response) = try await URLSession.shared.download(from: downloadURL)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    await MainActor.run { self.setupState = .error(message: "Download failed.") }
                    return
                }
                try FileManager.default.moveItem(at: tempFile, to: zipURL)

                await MainActor.run {
                    self.setupState = .installing(log: "Extracting Ollama.app to /Applications…")
                }

                let ok = await self.runProcess(
                    executable: "/usr/bin/ditto",
                    arguments: ["-x", "-k", zipURL.path, "/Applications"]
                ) { _ in }

                try? FileManager.default.removeItem(at: zipURL)

                if ok && FileManager.default.fileExists(atPath: "/Applications/Ollama.app") {
                    await self.launchOllamaAfterInstall()
                } else {
                    await MainActor.run {
                        self.setupState = .error(message: "Could not extract Ollama.app to /Applications.")
                    }
                }
            } catch {
                await MainActor.run {
                    self.setupState = .error(message: "Install failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func launchOllamaAfterInstall() async {
        guard !Task.isCancelled else { return }
        setupState = .installing(log: "Starting Ollama…")
        if isOllamaAppInstalled() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try? await NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: "/Applications/Ollama.app"),
                configuration: config
            )
            guard !Task.isCancelled else { return }
        }

        for _ in 0..<20 {
            guard !Task.isCancelled else { return }
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            if await isOllamaReachable() {
                break
            }
            guard !Task.isCancelled else { return }
        }

        guard !Task.isCancelled else { return }
        if findOllamaExecutable() == "/Applications/Ollama.app/Contents/Resources/ollama" &&
            !FileManager.default.fileExists(atPath: "/usr/local/bin/ollama") {
            setupState = .needsAdminLink
            return
        }

        await checkAndStartOllama()
    }

    func retryAfterAdminLink() {
        Task {
            await checkAndStartOllama()
        }
    }

    func startOllama(showCheckingState: Bool = true) async {
        guard !Task.isCancelled else { return }
        if showCheckingState {
            setupState = .checking
        }

        if isOllamaAppInstalled() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try? await NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: "/Applications/Ollama.app"),
                configuration: config
            )
            guard !Task.isCancelled else { return }
        } else if let exe = findOllamaExecutable() {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: exe)
            process.arguments = ["serve"]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
        } else {
            setupState = .notInstalled
            return
        }

        for _ in 0..<24 {
            guard !Task.isCancelled else { return }
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            if await isOllamaReachable() {
                guard !Task.isCancelled else { return }
                await refreshModels()
                return
            }
            guard !Task.isCancelled else { return }
        }

        guard !Task.isCancelled else { return }
        setupState = .notRunning
    }

    func refreshModels() async {
        let url = ollamaBaseURL.appendingPathComponent("api/tags")
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                setupState = .notRunning
                return
            }

            struct TagsResponse: Decodable {
                let models: [OllamaModelInfo]
            }

            let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
            availableModels = decoded.models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            if availableModels.isEmpty {
                selectedModel = ""
                setupState = .noModels
            } else {
                let savedModel = UserDefaults.standard.string(forKey: Self.selectedModelKey) ?? ""
                if availableModels.contains(where: { $0.name == selectedModel }) {
                    // keep current
                } else if !savedModel.isEmpty && availableModels.contains(where: { $0.name == savedModel }) {
                    selectedModel = savedModel
                } else if let preferred = availableModels.first(where: { $0.name == defaultModelTag }) {
                    selectedModel = preferred.name
                } else {
                    selectedModel = availableModels[0].name
                }
                setupState = .ready
            }
        } catch {
            if Task.isCancelled { return }
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            setupState = .notRunning
        }
    }

    func pullModel(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if case .pulling = setupState { return }
        guard deletingModel == nil else { return }
        modelActionStatus = ""
        modelActionIsError = false
        setupState = .pulling(model: trimmed, status: "Starting download…", progress: 0.0)

        Task {
            let url = ollamaBaseURL.appendingPathComponent("api/pull")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 3600

            let body: [String: Any] = ["model": trimmed, "stream": true]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)

            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    setupState = .error(message: "Failed to start pulling \(trimmed).")
                    modelActionStatus = "Failed to pull \(trimmed)."
                    modelActionIsError = true
                    return
                }

                struct PullChunk: Decodable {
                    let status: String?
                    let total: Double?
                    let completed: Double?
                    let error: String?
                }

                var didReceiveSuccess = false

                for try await line in bytes.lines {
                    guard let data = line.data(using: .utf8),
                          let chunk = try? JSONDecoder().decode(PullChunk.self, from: data) else {
                        continue
                    }
                    if let err = chunk.error {
                        setupState = .error(message: err)
                        modelActionStatus = err
                        modelActionIsError = true
                        return
                    }
                    if chunk.status?.lowercased() == "success" {
                        didReceiveSuccess = true
                    }
                    let status = chunk.status ?? "Downloading…"
                    let progress: Double
                    if let total = chunk.total, total > 0, let completed = chunk.completed {
                        progress = min(max(completed / total, 0.0), 1.0)
                    } else {
                        progress = 0.0
                    }
                    setupState = .pulling(model: trimmed, status: status, progress: progress)
                }

                guard didReceiveSuccess else {
                    let message = "Pull interrupted before completion for \(trimmed)."
                    setupState = .error(message: message)
                    modelActionStatus = message
                    modelActionIsError = true
                    return
                }

                await refreshModels()
                if case .ready = setupState, let installed = installedModel(matching: trimmed) {
                    customModelTag = ""
                    selectedModel = installed.name
                    modelActionStatus = "Installed \(installed.name)"
                    modelActionIsError = false
                } else if case .ready = setupState {
                    modelActionStatus = "Pull finished, but \(trimmed) was not found in Ollama's model list."
                    modelActionIsError = true
                } else {
                    modelActionStatus = "Downloaded \(trimmed), but failed to refresh model list."
                    modelActionIsError = true
                }
            } catch {
                let message = "Pull failed: \(error.localizedDescription)"
                setupState = .error(message: message)
                modelActionStatus = message
                modelActionIsError = true
            }
        }
    }

    func pullCustomModel() {
        pullModel(customModelTag)
    }

    func deleteModel(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, deletingModel == nil else { return }
        if case .pulling = setupState { return }

        deletingModel = trimmed
        modelActionStatus = "Removing \(trimmed)…"
        modelActionIsError = false

        Task {
            let url = ollamaBaseURL.appendingPathComponent("api/delete")
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 30
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": trimmed])

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 || code == 204 {
                    if selectedModel == trimmed {
                        selectedModel = ""
                    }
                    deletingModel = nil
                    modelActionStatus = "Removed \(trimmed)"
                    modelActionIsError = false
                    await refreshModels()
                } else {
                    let serverMessage = Self.extractErrorMessage(from: data) ?? "HTTP \(code)"
                    deletingModel = nil
                    modelActionStatus = "Failed to remove \(trimmed): \(serverMessage)"
                    modelActionIsError = true
                }
            } catch {
                deletingModel = nil
                modelActionStatus = "Failed to remove \(trimmed): \(error.localizedDescription)"
                modelActionIsError = true
            }
        }
    }

    func formatModelSize(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = obj["error"] as? String else {
            return nil
        }
        return message
    }

    private nonisolated func runProcess(
        executable: String,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else { return }
                let lastLine = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text
                onLine(lastLine)
            }

            process.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: proc.terminationStatus == 0)
            }

            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Smart File Indexing & Autocomplete (@, Japanese Kana/Romaji, Spotlight Fallback)

    func indexCommonFolders() {
        Task { @MainActor [weak self] in
            let entries = await Task.detached(priority: .utility) {
                LauncherEngine.scanCommonFolders()
            }.value

            guard let self else { return }
            self.indexedEntries = entries
            if self.isShowingFileQuery {
                self.lastSearchKey = nil
                self.updateFileSuggestions()
            }
        }
    }

    private nonisolated static func scanCommonFolders() -> [FileEntry] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Downloads")
        ]
        let skippedDirNames: Set<String> = [
            "node_modules", ".git", "DerivedData", ".build", "Pods", ".Trash", "__pycache__"
        ]
        let fm = FileManager.default
        var entries: [FileEntry] = []
        var seen = Set<String>()
        let perRootLimit = 2000

        for root in roots {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            var rootCount = 0
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
                if isDir && skippedDirNames.contains(url.lastPathComponent) {
                    enumerator.skipDescendants()
                    continue
                }
                if rootCount >= perRootLimit { break }
                let path = url.standardizedFileURL.path
                if seen.insert(path).inserted {
                    entries.append(FileEntry(url: url, name: url.lastPathComponent, isDirectory: isDir))
                    rootCount += 1
                }
            }
        }

        return entries
    }

    func updateFileSuggestions() {
        if let suppressedPrompt {
            if prompt == suppressedPrompt {
                return
            }
            self.suppressedPrompt = nil
        }

        guard let token = activeFileToken() else {
            clearFileSuggestions()
            return
        }

        openHeaderMenu = nil
        isShowingFileQuery = true
        let query = token.query

        let searchKey = "\(token.directoryURL?.path ?? "GLOBAL")|\(query)"
        if searchKey != lastSearchKey {
            lastSearchKey = searchKey
            spotlightResults = []
            spotlightTask?.cancel()
            selectedFileIndex = 0
            hasNavigatedFileSuggestions = false

            if token.directoryURL == nil && query.count >= 2 {
                runSpotlightSearch(query: query)
            }
        }

        let previousSelectedPath = selectedFileEntry()?.url.path
        let updated = computeFileSuggestions(for: token)
        fileSuggestions = updated

        if updated.isEmpty {
            selectedFileIndex = 0
            hasNavigatedFileSuggestions = false
        } else if let prevPath = previousSelectedPath,
                  let preservedIdx = updated.firstIndex(where: { $0.url.path == prevPath }) {
            selectedFileIndex = preservedIdx
        } else {
            selectedFileIndex = min(selectedFileIndex, updated.count - 1)
        }
    }

    func setSelectedFileIndex(_ index: Int) {
        guard fileSuggestions.indices.contains(index), selectedFileIndex != index else { return }
        selectedFileIndex = index
        hasNavigatedFileSuggestions = false
    }

    func selectNextFileSuggestion() {
        guard !fileSuggestions.isEmpty else { return }
        if !hasNavigatedFileSuggestions {
            hasNavigatedFileSuggestions = true
            selectedFileIndex = min(max(selectedFileIndex, 0), fileSuggestions.count - 1)
            return
        }
        selectedFileIndex = (selectedFileIndex + 1) % fileSuggestions.count
    }

    func selectPreviousFileSuggestion() {
        guard !fileSuggestions.isEmpty else { return }
        if !hasNavigatedFileSuggestions {
            hasNavigatedFileSuggestions = true
            selectedFileIndex = fileSuggestions.count - 1
            return
        }
        selectedFileIndex = (selectedFileIndex - 1 + fileSuggestions.count) % fileSuggestions.count
    }

    func selectedFileEntry() -> FileEntry? {
        guard isShowingFileQuery, !fileSuggestions.isEmpty else { return nil }
        let idx = min(max(selectedFileIndex, 0), fileSuggestions.count - 1)
        return fileSuggestions[idx]
    }

    @discardableResult
    func confirmSelectedFileSuggestion() -> Bool {
        guard let entry = selectedFileEntry() else { return false }
        insertFilePath(entry.url, isDirectory: entry.isDirectory)
        return true
    }

    @discardableResult
    func browseSelectedFolder() -> Bool {
        guard let entry = selectedFileEntry(), entry.isDirectory else { return false }
        browseFolder(entry.url)
        return true
    }

    private func computeFileSuggestions(for token: (range: Range<String.Index>, directoryURL: URL?, query: String)) -> [FileEntry] {
        let query = token.query

        if let dirURL = token.directoryURL {
            let children = listDirectory(dirURL)
            if query.isEmpty {
                return Array(children.prefix(Self.maxFileSuggestions))
            }
            return rankEntries(children, query: query, limit: Self.maxFileSuggestions)
        } else {
            if query.isEmpty {
                return Array(rootShortcuts().prefix(Self.maxFileSuggestions))
            }
            var pool = rootShortcuts() + indexedEntries + spotlightResults
            var seen = Set<String>()
            pool = pool.filter { seen.insert($0.url.standardizedFileURL.path).inserted }
            return rankEntries(pool, query: query, limit: Self.maxFileSuggestions)
        }
    }

    private func rootShortcuts() -> [FileEntry] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let items: [(String, URL)] = [
            ("Desktop", home.appendingPathComponent("Desktop")),
            ("Documents", home.appendingPathComponent("Documents")),
            ("Downloads", home.appendingPathComponent("Downloads")),
            ("Home (~)", home),
            ("Applications", URL(fileURLWithPath: "/Applications")),
            ("/ (Root)", URL(fileURLWithPath: "/"))
        ]
        return items.compactMap { label, url in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return FileEntry(url: url, name: label, isDirectory: true, isShortcut: true)
        }
    }

    private nonisolated static let companionDirectories: [String: [String]] = [
        "/Applications": ["/System/Applications"],
        "/Applications/Utilities": ["/System/Applications/Utilities"]
    ]

    private func listDirectory(_ dirURL: URL) -> [FileEntry] {
        let standardized = dirURL.standardizedFileURL
        if cachedDirectoryURL == standardized {
            return cachedDirectoryEntries
        }
        let fm = FileManager.default
        var searchDirs: [URL] = [standardized]
        if let companions = Self.companionDirectories[standardized.path] {
            searchDirs.append(contentsOf: companions.map { URL(fileURLWithPath: $0) })
        }
        var didReadAny = false
        var seenNames = Set<String>()
        var entries: [FileEntry] = []

        for dir in searchDirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            didReadAny = true

            for url in urls {
                let key = url.lastPathComponent.lowercased()
                guard seenNames.insert(key).inserted else { continue }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
                entries.append(FileEntry(url: url, name: url.lastPathComponent, isDirectory: isDir))
            }
        }

        guard didReadAny else { return [] }
        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        cachedDirectoryURL = standardized
        cachedDirectoryEntries = entries
        return entries
    }

    private func runSpotlightSearch(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }

        spotlightTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }

            let processBox = SpotlightProcessBox()
            let outputData: Data? = await withTaskCancellationHandler {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
                let escaped = trimmed
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let safeQuery = "kMDItemFSName == \"*\(escaped)*\"cd"
                process.arguments = ["-onlyin", NSHomeDirectory(), safeQuery]

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = Pipe()

                defer { processBox.clear() }
                do {
                    guard try processBox.run(process) else { return nil }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard !Task.isCancelled else { return nil }
                    return data
                } catch {
                    return nil
                }
            } onCancel: {
                processBox.cancel()
            }

            guard let data = outputData,
                  let output = String(data: data, encoding: .utf8),
                  !Task.isCancelled else { return }

            let paths = output.split(whereSeparator: \.isNewline).prefix(30).map(String.init)
            let entries: [FileEntry] = paths.compactMap { path in
                if path.contains("/Library/Caches/") || path.contains("/.Trash/") { return nil }
                let url = URL(fileURLWithPath: path)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
                let isPkg = url.pathExtension.lowercased() == "app"
                return FileEntry(url: url, name: url.lastPathComponent, isDirectory: isDir.boolValue && !isPkg)
            }

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.spotlightResults = entries
                if let token = self.activeFileToken(), token.directoryURL == nil, token.query == query {
                    let prevPath = self.selectedFileEntry()?.url.path
                    let updated = self.computeFileSuggestions(for: token)
                    self.fileSuggestions = updated
                    if updated.isEmpty {
                        self.selectedFileIndex = 0
                        self.hasNavigatedFileSuggestions = false
                    } else if let prevPath,
                              let preservedIdx = updated.firstIndex(where: { $0.url.path == prevPath }) {
                        self.selectedFileIndex = preservedIdx
                    } else {
                        self.selectedFileIndex = min(self.selectedFileIndex, updated.count - 1)
                    }
                }
            }
        }
    }

    private func activeFileToken() -> (range: Range<String.Index>, directoryURL: URL?, query: String)? {
        guard !prompt.isEmpty else { return nil }
        guard let lastChar = prompt.last, !lastChar.isWhitespace else { return nil }

        if let atRange = prompt.range(of: "@", options: .backwards) {
            let validBoundary: Bool
            if atRange.lowerBound == prompt.startIndex {
                validBoundary = true
            } else {
                let before = prompt[prompt.index(before: atRange.lowerBound)]
                validBoundary = before.isWhitespace
            }

            if validBoundary {
                let afterAt = String(prompt[atRange.upperBound...])
                let range = atRange.lowerBound..<prompt.endIndex
                if let token = makeAtFileToken(range: range, afterAt: afterAt) {
                    return token
                }
            }
        }

        if let pathRange = lastStandalonePathRange(in: prompt) {
            let token = String(prompt[pathRange])
            if let parsed = splitQuotedToken(token), parsed.isClosed {
                let isDirectoryPath = parsed.inside.hasSuffix("/") || parsed.inside == "~"
                if !isDirectoryPath {
                    return nil
                }
            }
            let parsed = parseDirectoryAndQuery(from: token)
            if parsed.dir != nil {
                return (pathRange, parsed.dir, parsed.query)
            }
        }

        return nil
    }

    private func makeAtFileToken(
        range: Range<String.Index>,
        afterAt: String
    ) -> (range: Range<String.Index>, directoryURL: URL?, query: String)? {
        if let parsed = splitQuotedToken(afterAt) {
            if parsed.isClosed {
                let isDir = parsed.inside.hasSuffix("/") || parsed.inside == "~"
                let validAfter = !parsed.after.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" })
                    && !parsed.after.contains("&&")
                guard isDir, validAfter else { return nil }
            }
            let startsLikePath = parsed.inside.hasPrefix("/")
                || parsed.inside.hasPrefix("~/")
                || parsed.inside == "~"
            if afterAt.contains(where: \.isWhitespace) && !startsLikePath {
                return nil
            }
            let dirAndQuery = parseDirectoryAndQuery(from: afterAt)
            return (range, dirAndQuery.dir, dirAndQuery.query)
        }

        if afterAt.contains(where: \.isWhitespace) {
            let startsLikePath = afterAt.hasPrefix("/") || afterAt.hasPrefix("~/")
            guard startsLikePath, !afterAt.contains("&&") else { return nil }
            if let wsIdx = afterAt.firstIndex(where: \.isWhitespace) {
                let firstChunk = String(afterAt[..<wsIdx])
                let expandedFirst = (firstChunk as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: expandedFirst, isDirectory: &isDir),
                   !isDir.boolValue {
                    return nil
                }
            }
            let parsed = parseDirectoryAndQuery(from: afterAt)
            guard parsed.dir != nil else { return nil }
            return (range, parsed.dir, parsed.query)
        }

        let parsed = parseDirectoryAndQuery(from: afterAt)
        return (range, parsed.dir, parsed.query)
    }

    private func lastStandalonePathRange(in text: String) -> Range<String.Index>? {
        if let quoteStart = lastStandaloneQuoteStart(in: text) {
            return quoteStart..<text.endIndex
        }

        var start = text.startIndex
        if let wsIndex = text.lastIndex(where: { $0.isWhitespace }) {
            start = text.index(after: wsIndex)
        }
        if let ampRange = text[start...].range(of: "&&", options: .backwards) {
            start = ampRange.upperBound
        }

        let candidate = text[start...]
        guard candidate.hasPrefix("/") || candidate.hasPrefix("~/") || candidate == "~" else {
            return nil
        }
        return start..<text.endIndex
    }

    private func lastStandaloneQuoteStart(in text: String) -> String.Index? {
        var idx = text.startIndex
        var activeQuote: Character? = nil
        var activeStart: String.Index? = nil
        var lastClosedStart: String.Index? = nil
        var lastClosedEnd: String.Index? = nil

        while idx < text.endIndex {
            let ch = text[idx]
            if let quote = activeQuote {
                if ch == "\\" && quote == "\"" {
                    let next = text.index(after: idx)
                    if next < text.endIndex {
                        idx = text.index(after: next)
                        continue
                    }
                }
                if ch == quote {
                    lastClosedStart = activeStart
                    lastClosedEnd = text.index(after: idx)
                    activeQuote = nil
                    activeStart = nil
                }
            } else if ch == "\"" || ch == "'" {
                let atBoundary = idx == text.startIndex || text[text.index(before: idx)].isWhitespace
                if atBoundary {
                    activeQuote = ch
                    activeStart = idx
                }
            }
            idx = text.index(after: idx)
        }

        if let activeStart { return activeStart }
        if let lastClosedStart, let lastClosedEnd {
            if lastClosedEnd == text.endIndex {
                return lastClosedStart
            }
            let tail = text[lastClosedEnd...]
            let isValidSuffix = !tail.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" })
                && !tail.contains("&&")
            if isValidSuffix {
                let candidate = String(text[lastClosedStart..<text.endIndex])
                if let parsed = splitQuotedToken(candidate),
                   parsed.isClosed,
                   (parsed.inside.hasPrefix("/") || parsed.inside.hasPrefix("~/")),
                   (parsed.inside.hasSuffix("/") || parsed.inside == "~") {
                    return lastClosedStart
                }
            }
        }
        return nil
    }

    private func splitQuotedToken(_ raw: String) -> (quote: Character, inside: String, after: String, isClosed: Bool)? {
        guard let quote = raw.first, quote == "\"" || quote == "'" else { return nil }
        var idx = raw.index(after: raw.startIndex)
        var inside = ""

        while idx < raw.endIndex {
            let ch = raw[idx]
            if ch == "\\" && quote == "\"" {
                let next = raw.index(after: idx)
                if next < raw.endIndex {
                    inside.append(raw[next])
                    idx = raw.index(after: next)
                    continue
                }
            }
            if ch == quote {
                let afterStart = raw.index(after: idx)
                return (quote, inside, String(raw[afterStart...]), true)
            }
            inside.append(ch)
            idx = raw.index(after: idx)
        }

        return (quote, inside, "", false)
    }

    private func parseDirectoryAndQuery(from raw: String) -> (dir: URL?, query: String) {
        if raw.isEmpty { return (nil, "") }

        let cleaned: String
        if let parsed = splitQuotedToken(raw) {
            if parsed.isClosed && !parsed.after.isEmpty {
                if parsed.inside.hasSuffix("/") || parsed.inside == "~" {
                    cleaned = parsed.inside + parsed.after
                } else {
                    return (nil, parsed.after)
                }
            } else {
                cleaned = parsed.inside
            }
        } else {
            cleaned = raw
        }

        if cleaned.isEmpty { return (nil, "") }

        let expanded: String
        if cleaned == "~" {
            expanded = NSHomeDirectory() + "/"
        } else if cleaned.hasPrefix("~/") {
            let base = (cleaned as NSString).expandingTildeInPath
            expanded = (cleaned.hasSuffix("/") && !base.hasSuffix("/")) ? base + "/" : base
        } else if cleaned.hasPrefix("/") {
            expanded = cleaned
        } else {
            return (nil, cleaned)
        }

        if expanded.hasSuffix("/") {
            let url = URL(fileURLWithPath: expanded)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return (url, "")
            }
            return (nil, "")
        }

        let ns = expanded as NSString
        let parent = ns.deletingLastPathComponent
        let leaf = ns.lastPathComponent
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: parent, isDirectory: &isDir), isDir.boolValue {
            return (URL(fileURLWithPath: parent), leaf)
        }

        return (nil, leaf)
    }

    func clearFileSuggestions() {
        spotlightTask?.cancel()
        isShowingFileQuery = false
        fileSuggestions = []
        selectedFileIndex = 0
        hasNavigatedFileSuggestions = false
        lastSearchKey = nil
        cachedDirectoryURL = nil
        cachedDirectoryEntries = []
    }

    func browseFolder(_ url: URL) {
        let path = url.standardizedFileURL.path
        let displayPath = path.hasSuffix("/") ? path : path + "/"
        if let token = activeFileToken() {
            let prefix = prompt[..<token.range.lowerBound]
            prompt = prefix + "@" + displayPath
        } else {
            let spacer = (prompt.isEmpty || prompt.hasSuffix(" ")) ? "" : " "
            prompt += spacer + "@" + displayPath
        }
        updateFileSuggestions()
        if isFileOpsMode {
            refreshFileOperationPlan()
        }
        focusTrigger += 1
    }

    func insertFilePath(_ url: URL, isDirectory: Bool? = nil) {
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
            || url.pathExtension.lowercased() == "app"
        let resolvedIsDir: Bool
        if let isDirectory {
            resolvedIsDir = isDirectory && !isPackage
        } else {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            resolvedIsDir = (values?.isDirectory ?? false) && !(values?.isPackage ?? false) && !isPackage
        }
        let replacement = FileOperationParser.formatPromptPath(url, isDirectory: resolvedIsDir)

        let updated: String
        if let token = activeFileToken() {
            let prefix = prompt[..<token.range.lowerBound]
            updated = prefix + replacement
        } else {
            let spacer = (prompt.isEmpty || prompt.hasSuffix(" ")) ? "" : " "
            updated = prompt + spacer + replacement
        }

        if resolvedIsDir {
            suppressedPrompt = nil
            cachedDirectoryURL = nil
            cachedDirectoryEntries = []
            prompt = updated
            updateFileSuggestions()
        } else {
            suppressedPrompt = updated
            prompt = updated
            clearFileSuggestions()
        }

        if isFileOpsMode {
            refreshFileOperationPlan()
        }
        focusTrigger += 1
    }

    // MARK: - Fuzzy / Subsequence / Kana / Romaji Ranking

    private func rankEntries(_ entries: [FileEntry], query: String, limit: Int) -> [FileEntry] {
        let normalizedQuery = query.lowercased().precomposedStringWithCanonicalMapping
        let hiraganaQuery = normalizedQuery
            .applyingTransform(.hiraganaToKatakana, reverse: true)?
            .applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .applyingTransform(.latinToHiragana, reverse: false) ?? normalizedQuery

        var scored: [(FileEntry, Int)] = []
        scored.reserveCapacity(min(entries.count, 128))

        for entry in entries {
            let score = fuzzyScore(entry: entry, rawQuery: normalizedQuery, hiraganaQuery: hiraganaQuery)
            if score > 0 {
                scored.append((entry, score))
            }
        }

        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            if $0.0.isDirectory != $1.0.isDirectory { return $0.0.isDirectory }
            return $0.0.name.count < $1.0.name.count
        }

        return Array(scored.prefix(limit).map(\.0))
    }

    private func fuzzyScore(entry: FileEntry, rawQuery: String, hiraganaQuery: String) -> Int {
        let name = entry.normalizedName
        let nameHira = entry.hiraganaName
        let nameRomaji = entry.romajiName
        let parent = entry.normalizedParent

        if name == rawQuery { return 1000 }
        if name.hasPrefix(rawQuery) { return 850 }
        if nameHira.hasPrefix(hiraganaQuery) { return 820 }
        if nameRomaji.hasPrefix(rawQuery) { return 780 }
        if name.contains(rawQuery) { return 650 }
        if nameHira.contains(hiraganaQuery) { return 620 }
        if nameRomaji.contains(rawQuery) { return 580 }

        if isSubsequence(rawQuery, of: name) { return 460 }
        if rawQuery.count >= 2 && isSubsequence(rawQuery, of: nameRomaji) { return 420 }
        if isSubsequence(hiraganaQuery, of: nameHira) { return 430 }

        if rawQuery.count >= 3 {
            let stem = (name as NSString).deletingPathExtension
            let dist = levenshtein(rawQuery, stem.prefix(rawQuery.count + 2).description)
            if dist <= 1 { return 360 }
            if dist == 2 && rawQuery.count >= 5 { return 280 }
        }

        if parent.contains(rawQuery) { return 220 }
        return 0
    }

    private func isSubsequence(_ pattern: String, of text: String) -> Bool {
        guard !pattern.isEmpty else { return true }
        var pIdx = pattern.startIndex
        var tIdx = text.startIndex
        while pIdx < pattern.endIndex && tIdx < text.endIndex {
            if pattern[pIdx] == text[tIdx] {
                pIdx = pattern.index(after: pIdx)
            }
            tIdx = text.index(after: tIdx)
        }
        return pIdx == pattern.endIndex
    }

    private func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }

        var prev = Array(0...bChars.count)
        var curr = Array(repeating: 0, count: bChars.count + 1)

        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }

    // MARK: - Quick Chips & Clipboard

    func applyQuickChip(_ chip: QuickChip) {
        openHeaderMenu = nil
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            prompt = chip.prompt
        } else if let existing = quickChips
            .sorted(by: { $0.prompt.count > $1.prompt.count })
            .first(where: { prompt.hasPrefix($0.prompt) }) {
            let body = String(prompt.dropFirst(existing.prompt.count))
            prompt = chip.prompt + body
        } else {
            prompt = chip.prompt + prompt
        }
        focusTrigger += 1
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @discardableResult
    func copyResponse() -> Bool {
        let text = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        copyToClipboard(text)
        isResponseCopied = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.isResponseCopied = false
        }
        return true
    }

    // MARK: - Ollama Streaming Request + Auto-Retry & Cancellation

    func cancelRequest(showCancelledMessage: Bool) {
        requestGeneration &+= 1
        currentRequestTask?.cancel()
        currentRequestTask = nil
        isLoading = false
        if showCancelledMessage {
            statusText = "Cancelled"
        }
    }

    func sendToOllama() {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !selectedModel.isEmpty else { return }

        openHeaderMenu = nil
        clearFileSuggestions()
        requestGeneration &+= 1
        let activeGeneration = requestGeneration

        currentRequestTask?.cancel()
        responseText = ""
        isResponseCopied = false
        copyFeedbackTask?.cancel()
        statusText = enableThinking ? "Thinking…" : "Generating…"
        isLoading = true

        currentRequestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performChatStream(
                promptText: trimmed,
                generation: activeGeneration,
                systemRuleOverride: nil,
                hasInitialPrefix: false
            )
        }
    }

    func analyzeClipboardLog() {
        guard !isShowingSettings, !isExecutingFileOperation, !isLoading else { return }
        guard !shouldShowSetupCard, !selectedModel.isEmpty else {
            showFooterNotice("Ollama is not ready", isError: true)
            return
        }
        guard let raw = NSPasteboard.general.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showFooterNotice("Clipboard is empty", isError: true)
            return
        }
        
        openHeaderMenu = nil
        clearFileSuggestions()
        if isFileOpsMode {
            isFileOpsMode = false
            fileOperationPlan = .idle
            fileOperationResult = nil
            lastExecutedFilePrompt = nil
        }
        
        requestGeneration &+= 1
        let activeGeneration = requestGeneration
        
        currentRequestTask?.cancel()
        responseText = ""
        isResponseCopied = false
        copyFeedbackTask?.cancel()
        statusText = "Scanning log locally…"
        isLoading = true
        
        currentRequestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let analysis = await Task.detached(priority: .userInitiated) {
                LogAnalyzer.analyze(raw)
            }.value
            guard !Task.isCancelled, self.requestGeneration == activeGeneration else { return }
            
            self.responseText = analysis.formattedHeader + "\n\n--- Local AI Summary ---\n"
            self.statusText = self.enableThinking ? "Thinking…" : "Analyzing log…"
            
            let systemRule = """
            Analyze the log using only facts present in it. Do not invent versions, files, or fixes.
            Reply in plain text (no fences) with exactly these 3 lines:
            1. Error / Conflict: quote the exact failing line, package, or conflict (or "Not clear in excerpt").
            2. Versions: list required vs. locked/conflicting versions shown (or "None shown").
            3. Check First: one concrete file, pin, or read-only check to inspect first.
            """
            await self.performChatStream(
                promptText: analysis.buildLLMPrompt(),
                generation: activeGeneration,
                systemRuleOverride: systemRule,
                hasInitialPrefix: true
            )
        }
    }

    private func performChatStream(
        promptText: String,
        generation: UInt64,
        systemRuleOverride: String?,
        hasInitialPrefix: Bool
    ) async {
        let outcome = await streamOnce(
            promptText: promptText,
            generation: generation,
            systemRuleOverride: systemRuleOverride,
            hasInitialPrefix: hasInitialPrefix
        )
        
        if !Task.isCancelled && requestGeneration == generation {
            switch outcome {
            case .succeeded:
                break
            case .failed(let message):
                statusText = message
            case .unreachable:
                statusText = "Restarting Ollama…"
                await startOllama(showCheckingState: false)
                guard !Task.isCancelled, requestGeneration == generation else { return }
                guard case .ready = setupState else {
                    if case .noModels = setupState {
                        statusText = "No local models installed"
                    } else {
                        statusText = "Could not reach Ollama"
                    }
                    break
                }
                let retried = await streamOnce(
                    promptText: promptText,
                    generation: generation,
                    systemRuleOverride: systemRuleOverride,
                    hasInitialPrefix: hasInitialPrefix
                )
                guard !Task.isCancelled, requestGeneration == generation else { return }
                switch retried {
                case .succeeded:
                    break
                case .failed(let message):
                    statusText = message
                case .unreachable:
                    statusText = "Could not reach Ollama"
                }
            }
        }
        
        if requestGeneration == generation {
            isLoading = false
            currentRequestTask = nil
        }
    }

    private func streamOnce(
        promptText: String,
        generation: UInt64,
        systemRuleOverride: String? = nil,
        hasInitialPrefix: Bool = false
    ) async -> StreamOutcome {
        let url = ollamaBaseURL.appendingPathComponent("api/chat")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120

        let ctx = effectivePromptContext()

        let modeRule: String
        if let systemRuleOverride {
            modeRule = systemRuleOverride
        } else {
            switch currentContextKind {
            case .terminal:
                modeRule = """
                Command request: output only macOS bash command(s), one per line. Quote paths with spaces. Prefer dry-run or -n when supported. No prose or fences.
                Typo check: if a command fails due to a 1-2 char typo, show the corrected command first.
                Error/log question: 2-4 plain-text lines. State only what the input shows; do not guess hidden causes.
                """
            case .finder:
                modeRule = """
                Batch/conditional file task: output only safe macOS bash command(s), one per line. Quote paths with spaces. Prefer dry-run or -n when supported. No prose or fences.
                Other questions: answer concisely in plain text (max 3 lines).
                """
            case .code:
                modeRule = """
                Code or refactor request: return only the updated snippet and at most 1 short note. Do not assume Swift unless the code or app is Swift.
                Error question: 2-4 plain-text lines. State only what the text shows; do not invent fixes for unseen code.
                Command request: bash command(s) only, one per line, quoted paths.
                """
            case .browser:
                modeRule = """
                Focus on summarizing, extracting key points, or rewriting text concisely. Match the requested format.
                If asked for a terminal command, output bash command(s) only, quoted paths.
                """
            case .general:
                modeRule = """
                Answer directly in plain text (2-5 lines unless asked otherwise).
                If asked for a terminal command, output bash command(s) only, one per line, quoted paths.
                """
            }
        }
        
        var systemLines: [String] = [
            "You are Flintlet, a concise macOS utility. Skip greetings and filler."
        ]
        if ctx.bundleID != nil {
            systemLines.append("App: \(ctx.displayName).")
        }
        systemLines.append(contentsOf: [
            "Reply in the user's language; keep commands and code as-is.",
            "Never claim you executed anything.",
            "Never output destructive delete commands (rm, rm -rf) unless explicitly asked.",
            modeRule
        ])
        let systemContext = systemLines.joined(separator: "\n")
        
        let reqBody: [String: Any] = [
            "model": selectedModel,
            "messages": [
                ["role": "system", "content": systemContext],
                ["role": "user", "content": promptText]
            ],
            "think": enableThinking,
            "stream": true,
            "keep_alive": "15m",
            "options": [
                "temperature": 0.1
            ]
        ]

        request.httpBody = try? JSONSerialization.data(withJSONObject: reqBody)

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable
            }
            guard http.statusCode == 200 else {
                var errorData = Data()
                for try await byte in bytes {
                    errorData.append(byte)
                    if errorData.count >= 4096 { break }
                }
                let detail = Self.extractErrorMessage(from: errorData) ?? "HTTP \(http.statusCode)"
                return .failed(message: "Ollama error: \(detail)")
            }
            
            struct ChatChunk: Decodable {
                struct Message: Decodable {
                    let content: String?
                    let thinking: String?
                }
                let message: Message?
                let done: Bool?
                let error: String?
            }

            var didReceiveContent = !hasInitialPrefix && !responseText.isEmpty
            
            for try await line in bytes.lines {
                guard !Task.isCancelled, requestGeneration == generation else { return .succeeded }
                guard let data = line.data(using: .utf8),
                        let chunk = try? JSONDecoder().decode(ChatChunk.self, from: data) else {
                    continue
                }
                if let err = chunk.error {
                    statusText = "Error: \(err)"
                    return .succeeded
                }
                if let thinking = chunk.message?.thinking, !thinking.isEmpty && !didReceiveContent {
                    statusText = "Thinking…"
                }
                if let piece = chunk.message?.content, !piece.isEmpty {
                    if statusText == "Thinking…" || statusText == "Generating…" || statusText == "Analyzing log…" {
                        statusText = ""
                    }
                    didReceiveContent = true
                    responseText += piece
                }
                if chunk.done == true {
                    if !didReceiveContent {
                        statusText = "No output returned"
                    } else if !hasInitialPrefix {
                        responseText = Self.stripOuterCodeFence(from: responseText)
                    }
                    break
                }
            }
            return .succeeded
        } catch {
            if Task.isCancelled || requestGeneration != generation {
                return .succeeded
            }
            if let urlError = error as? URLError {
                switch urlError.code {
                case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                    return .unreachable
                default:
                    return .failed(message: urlError.localizedDescription)
                }
            }
            return .failed(message: error.localizedDescription)
        }
    }
    
    private static func stripOuterCodeFence(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```") else { return text }
        
        let withoutOpenTicks = trimmed.dropFirst(3)
        guard let firstNewline = withoutOpenTicks.firstIndex(of: "\n") else { return text }
        
        let infoString = withoutOpenTicks[..<firstNewline]
            .trimmingCharacters(in: .whitespaces)
        guard infoString.range(of: #"^[A-Za-z0-9_+\-]*$"#, options: .regularExpression) != nil else {
            return text
        }
        
        let afterHeader = withoutOpenTicks[withoutOpenTicks.index(after: firstNewline)...]
        guard afterHeader.count >= 3, afterHeader.hasSuffix("```") else { return text }
        
        let body = afterHeader.dropLast(3)
        let inner: String
        if body.hasSuffix("\n") || body.trimmingCharacters(in: .whitespaces).isEmpty {
            inner = String(body)
        } else if let lastNewline = body.lastIndex(of: "\n"),
                  body[body.index(after: lastNewline)...].allSatisfy({ $0 == " " || $0 == "\t" }) {
            inner = String(body[..<lastNewline])
        } else {
            return text
        }
        
        guard !inner.contains("```") else { return text }
        let cleaned = inner.trimmingCharacters(in: .newlines)
        return cleaned.trimmingCharacters(in: .whitespaces).isEmpty ? text : cleaned
    }
    static let maxFileSuggestions = 8

    private enum StreamOutcome {
        case succeeded
        case unreachable
        case failed(message: String)
    }

    private func effectivePromptContext() -> (displayName: String, bundleID: String?) {
        switch manualAppContext {
        case .general:
            return ("General", nil)
        case .app(let app):
            return (app.name, app.bundleID)
        case nil:
            if targetBundleID.isEmpty {
                return ("General", nil)
            }
            return (targetAppName.isEmpty ? targetBundleID : targetAppName, targetBundleID)
        }
    }

    func installedModel(matching tag: String) -> OllamaModelInfo? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = availableModels.first(where: { $0.name == trimmed }) {
            return exact
        }
        if !trimmed.contains(":") {
            return availableModels.first(where: { $0.name == "\(trimmed):latest" })
        }
        return nil
    }

    nonisolated private final class SpotlightProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var isCancelled = false

        func run(_ process: Process) throws -> Bool {
            lock.lock()
            if isCancelled {
                lock.unlock()
                return false
            }
            self.process = process
            do {
                try process.run()
                lock.unlock()
                return true
            } catch {
                self.process = nil
                lock.unlock()
                throw error
            }
        }

        func cancel() {
            let target: Process?
            lock.lock()
            isCancelled = true
            target = process
            process = nil
            lock.unlock()

            if let target, target.isRunning {
                target.terminate()
            }
        }

        func clear() {
            lock.lock()
            process = nil
            lock.unlock()
        }
    }

    func togglePanelMode() {
        setPanelMode(panelMode == .pinned ? .panel : .pinned)
    }

    func setPanelMode(_ mode: PanelMode) {
        guard panelMode != mode else { return }
        panelMode = mode
        showFooterNotice(
            mode == .pinned
            ? "Pinned — stays open for drag & drop"
            : "Panel mode — auto-hides on blur",
            isError: false,
            durationNanos: 2_000_000_000
        )
    }

    func setFilePickerOpen(_ isOpen: Bool) {
        isFilePickerOpen = isOpen
    }

    func updateFileDropTarget(isActive: Bool, source: FileDropSource) {
        if isActive {
            dropExitTask?.cancel()
            dropExitTask = nil
            activeDropSources.insert(source)
            if !isDropTargeted {
                isDropTargeted = true
            }
        } else {
            activeDropSources.remove(source)
            if activeDropSources.isEmpty && isDropTargeted {
                dropExitTask?.cancel()
                dropExitTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard !Task.isCancelled, let self, self.activeDropSources.isEmpty else { return }
                    self.isDropTargeted = false
                }
            }
        }
    }

    func resetFileDropTarget() {
        dropExitTask?.cancel()
        dropExitTask = nil
        activeDropSources.removeAll()
        if isDropTargeted {
            isDropTargeted = false
        }
    }

    func openFilePicker() {
        guard !isShowingSettings, !isExecutingFileOperation, !isFilePickerOpen else { return }
        closeHeaderMenu()
        clearFileSuggestions()
        onRequestOpenFilePicker?()
    }

    func handleDroppedFiles(_ urls: [URL]) {
        resetFileDropTarget()
        guard !isShowingSettings, !isExecutingFileOperation else { return }
        let count = insertFilePaths(urls, sourceLabel: nil)
        if count > 0 {
            let label = count == 1 ? "1 item" : "\(count) items"
            showFooterNotice("Dropped \(label)", isError: false)
        }
    }

    @discardableResult
    func insertFilePaths(
        _ urls: [URL],
        replaceActiveAtToken: Bool = true,
        sourceLabel: String? = nil
    ) -> Int {
        guard !urls.isEmpty else { return 0 }
        var seen = Set<String>()
        var formatted: [String] = []

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let resolved = (rawURL as NSURL).filePathURL ?? rawURL
            let standardized = resolved.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path),
                  seen.insert(standardized.path).inserted else {
                continue
            }
            let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isPackage = (values?.isPackage == true) || standardized.pathExtension.lowercased() == "app"
            let isDir = (values?.isDirectory == true) && !isPackage
            formatted.append(FileOperationParser.formatPromptPath(standardized, isDirectory: isDir))
        }

        guard !formatted.isEmpty else { return 0 }
        closeHeaderMenu()

        let joined = formatted.joined(separator: " ")
        let updated: String
        if replaceActiveAtToken,
           let token = activeFileToken(),
           prompt[token.range].hasPrefix("@") {
            let prefix = prompt[..<token.range.lowerBound]
            updated = prefix + joined + " "
        } else {
            let spacer = (prompt.isEmpty || prompt.last?.isWhitespace == true) ? "" : " "
            updated = prompt + spacer + joined + " "
        }

        suppressedPrompt = updated
        prompt = updated
        clearFileSuggestions()
        if isFileOpsMode {
            refreshFileOperationPlan()
        }
        fileImportNotice = nil

        if let sourceLabel {
            let label = formatted.count == 1 ? "1 item" : "\(formatted.count) items"
            showFooterNotice("Inserted \(label) \(sourceLabel)", isError: false)
        }

        bringToKeyTrigger &+= 1
        focusTrigger += 1
        return formatted.count
    }

    func importFinderSelection() {
        guard !isShowingSettings, !isExecutingFileOperation, !isImportingFinderSelection else { return }
        closeHeaderMenu()
        clearFileSuggestions()

        let finderRunning = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.finder")
            .contains { !$0.isTerminated }
        guard finderRunning else {
            showFooterNotice("Finder is not running", isError: true)
            return
        }

        isImportingFinderSelection = true
        fileImportNotice = nil

        Task { @MainActor [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                LauncherEngine.fetchFinderSelection()
            }.value

            guard let self else { return }
            self.isImportingFinderSelection = false

            switch outcome {
            case .items(let urls):
                let inserted = self.insertFilePaths(urls, sourceLabel: "from Finder")
                if inserted == 0 {
                    self.showFooterNotice("No valid Finder items found", isError: true)
                }
            case .empty:
                self.showFooterNotice("No items selected in Finder", isError: false)
            case .finderNotRunning:
                self.showFooterNotice("Finder is not running", isError: true)
            case .permissionDenied:
                self.fileImportNotice = FileImportNotice(
                    message: "Allow Flintlet to control Finder in System Settings → Privacy & Security → Automation.",
                    isError: true,
                    offersAutomationSettings: true
                )
                self.bringToKeyTrigger &+= 1
            case .unresolvable:
                self.showFooterNotice("Selected Finder items have no file path", isError: true)
            case .failed(let message):
                self.fileImportNotice = FileImportNotice(
                    message: "Finder import failed: \(message)",
                    isError: true,
                    offersAutomationSettings: false
                )
            }
        }
    }

    func dismissFileImportNotice() {
        fileImportNotice = nil
    }

    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func showFooterNotice(_ message: String, isError: Bool, durationNanos: UInt64 = 2_800_000_000) {
        footerNotice = FileImportNotice(
            message: message,
            isError: isError,
            offersAutomationSettings: false
        )
        footerNoticeTask?.cancel()
        footerNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNanos)
            guard !Task.isCancelled, let self else { return }
            self.footerNotice = nil
        }
    }

    private nonisolated enum FinderSelectionOutcome: Sendable {
        case items([URL])
        case empty
        case finderNotRunning
        case permissionDenied
        case unresolvable
        case failed(String)
    }

    private nonisolated static func fetchFinderSelection() -> FinderSelectionOutcome {
        let script = """
tell application "Finder"
    set selectedItems to selection
    if (count of selectedItems) is 0 then
        return ""
    end if
    set outPaths to {}
    repeat with itemRef in selectedItems
        try
            set end of outPaths to POSIX path of (itemRef as alias)
        end try
    end repeat
    if (count of outPaths) is 0 then
        return "__FLINTLET_UNRESOLVABLE__"
    end if
    set sep to character id 30
    set oldDelims to AppleScript's text item delimiters
    set AppleScript's text item delimiters to sep
    set joined to outPaths as text
    set AppleScript's text item delimiters to oldDelims
    return joined
end tell
"""

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if errText.contains("-1743") { return .permissionDenied }
            if errText.contains("-600") { return .finderNotRunning }
            return .failed(errText.isEmpty ? "osascript exited with status \(process.terminationStatus)" : errText)
        }

        var raw = String(data: outData, encoding: .utf8) ?? ""
        if raw.hasSuffix("\n") { raw.removeLast() }
        if raw.isEmpty { return .empty }
        if raw == "__FLINTLET_UNRESOLVABLE__" { return .unresolvable }

        let urls = raw
            .split(separator: "\u{001E}", omittingEmptySubsequences: true)
            .map { URL(fileURLWithPath: String($0)).standardizedFileURL }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return urls.isEmpty ? .unresolvable : .items(urls)
    }
}

// MARK: - Local Clipboard Log Analyzer (No Accessibility Permission Needed)

nonisolated enum LogKind: String, Sendable {
    case composer = "Composer"
    case node = "npm / Node"
    case python = "pip / Python"
    case cargo = "Cargo / Rust"
    case swift = "Swift / Xcode"
    case generic = "Log"

    var firstCheckHint: String {
        switch self {
        case .composer:
            return "Check the package pinned in composer.lock, root composer.json, or your PHP/ext version first."
        case .node:
            return "Check the conflicting peer dependency range vs. installed version in package.json first."
        case .python:
            return "Check which package sets the tightest upper version bound in requirements/pyproject.toml first."
        case .cargo:
            return "Check the conflicting crate version constraint in Cargo.toml / Cargo.lock first."
        case .swift:
            return "Check the earliest compiler or linker error first (later errors often cascade)."
        case .generic:
            return "Check the first fatal/error line before chasing cascaded warnings below it."
        }
    }
}

nonisolated struct LogAnalysisResult: Sendable {
    let kind: LogKind
    let totalLines: Int
    let wasTruncated: Bool
    let matchedLineCount: Int
    let versionConstraints: [String]
    let excerpt: String
    let firstCheckHint: String

    var formattedHeader: String {
        var lines: [String] = [
            "[Local Log Scan · \(kind.rawValue)]",
            "Lines: \(totalLines)\(wasTruncated ? "+" : "") · Conflict/error lines matched: \(matchedLineCount)"
        ]
        if !versionConstraints.isEmpty {
            lines.append("Constraints: \(versionConstraints.joined(separator: ", "))")
        }
        lines.append("First check: \(firstCheckHint)")
        return lines.joined(separator: "\n")
    }

    func buildLLMPrompt() -> String {
        let constraintText = versionConstraints.isEmpty
        ? "None"
        : versionConstraints.joined(separator: ", ")
        return """
        Type: \(kind.rawValue)
        Versions found: \(constraintText)
        Hint: \(firstCheckHint)
            
        Log:
        \(excerpt)
        """
    }
}

nonisolated enum LogAnalyzer {
    static func analyze(_ raw: String) -> LogAnalysisResult {
        let wasTruncated = raw.count > 200_000
        let bounded = wasTruncated
            ? String(raw.prefix(40_000)) + "\n...\n" + String(raw.suffix(160_000))
            : raw

        let cleaned = stripANSI(bounded)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")
        let kind = detectKind(in: cleaned)
        let extracted = extractSignalLines(from: lines)
        let constraints = extractVersionConstraints(from: extracted.excerptLines)

        return LogAnalysisResult(
            kind: kind,
            totalLines: lines.count,
            wasTruncated: wasTruncated,
            matchedLineCount: extracted.matchedCount,
            versionConstraints: constraints,
            excerpt: extracted.excerptLines.joined(separator: "\n"),
            firstCheckHint: kind.firstCheckHint
        )
    }

    private static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{001B}\\[[0-9;]*[A-Za-z]",
            with: "",
            options: .regularExpression
        )
    }

    private static func detectKind(in text: String) -> LogKind {
        let lower = text.lowercased()
        if lower.contains("composer.json")
            || lower.contains("composer update")
            || lower.contains("composer require")
            || lower.contains("your requirements could not be resolved")
            || (lower.contains("problem ") && lower.contains("installation request for")) {
            return .composer
        }
        if lower.contains("eresolve")
            || lower.contains("npm err!")
            || lower.contains("conflicting peer dependency")
            || (lower.contains("peer dependency") && lower.contains("node"))
            || lower.contains("pnpm") {
            return .node
        }
        if lower.contains("resolutionimpossible")
            || lower.contains("conflicting dependencies")
            || lower.contains("traceback (most recent call last)")
            || (lower.contains("pip") && lower.contains("incompatible")) {
            return .python
        }
        if lower.contains("error[e") || lower.contains("failed to select a version") || lower.contains("cargo") {
            return .cargo
        }
        if lower.contains("no such module")
            || lower.contains("xcodebuild")
            || lower.contains("package.swift")
            || (lower.contains(".swift:") && lower.contains("error:")) {
            return .swift
        }
        return .generic
    }

    private static func extractSignalLines(from lines: [String]) -> (excerptLines: [String], matchedCount: Int) {
        let signalKeywords = [
            "problem ",
            "your requirements could not be resolved",
            "root composer.json requires",
            "installation request for",
            "requires php",
            "requires ext-",
            "does not satisfy",
            "conflicts with",
            "is locked to version",
            "don't install",
            "satisfiable",
            "conclusion:",
            "eresolve",
            "npm err!",
            "peer dep",
            "found:",
            "could not resolve",
            "unable to resolve",
            "resolutionimpossible",
            "failed to select a version",
            "fatal:",
            "error:",
            "error[",
            "exception",
            "traceback",
            "caused by:",
            "conflict",
            "incompatible",
            "mismatch",
            "permission denied",
            "no such file",
            "syntaxerror",
            "typeerror"
        ]

        var matchedIndices = Set<Int>()
        var keptIndices = Set<Int>()
        var insideIndentedBlock = false

        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                insideIndentedBlock = false
                continue
            }
            let lower = trimmed.lowercased()
            let isMatch = signalKeywords.contains(where: { lower.contains($0) })
            if isMatch {
                matchedIndices.insert(i)
                keptIndices.insert(i)
                insideIndentedBlock = true
                if i + 1 < lines.count && !lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    keptIndices.insert(i + 1)
                }
            } else if insideIndentedBlock && (line.hasPrefix(" ") || line.hasPrefix("\t") || trimmed.hasPrefix("- ") || trimmed.hasPrefix("-> ") || trimmed.hasPrefix("| ")) {
                keptIndices.insert(i)
            } else {
                insideIndentedBlock = false
            }
        }

        let sortedKept = keptIndices.sorted()
        let selectedLines: [String]
        if sortedKept.isEmpty {
            selectedLines = Array(lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(40))
        } else {
            selectedLines = Array(sortedKept.prefix(60)).map { lines[$0] }
        }

        var bounded: [String] = []
        var totalChars = 0
        let maxChars = 4_500
        for line in selectedLines {
            let clipped = line.count > 400 ? String(line.prefix(400)) + "…" : line
            if totalChars + clipped.count + 1 > maxChars && !bounded.isEmpty {
                bounded.append("… (excerpt truncated)")
                break
            }
            bounded.append(clipped)
            totalChars += clipped.count + 1
        }

        return (bounded, matchedIndices.count)
    }

    private static func extractVersionConstraints(from lines: [String]) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:\^|~|>=|<=|!=|==|>|<)\s*v?\d+(?:\.\d+){0,3}(?:-[A-Za-z0-9._-]+)?|\bv?\d+\.\d+(?:\.\d+)?(?:\.\*|\b)"#
        ) else {
            return []
        }

        let triggerKeywords = [
            "require", "lock", "conflict", "version", "php", "ext-",
            "found:", "installed", "incompatible", "peer", "satisf",
            "^", "~", ">=", "<=", "!=", "=="
        ]

        var seen = Set<String>()
        var results: [String] = []

        for line in lines {
            let lower = line.lowercased()
            guard triggerKeywords.contains(where: { lower.contains($0) }) else { continue }
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                let value = ns.substring(with: match.range).trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty, seen.insert(value).inserted else { continue }
                results.append(value)
                if results.count >= 12 {
                    return results
                }
            }
        }
        return results
    }
}
