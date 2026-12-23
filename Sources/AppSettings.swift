import Foundation

enum LiveAppAllowlist {
    static let defaultIdentifiers: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome",
        "com.google.antigravity",
        "com.openai.codex",
        "com.google.flow"
    ]

    static let defaultNameKeywords: [String] = [
        "Safari",
        "Google Chrome",
        "Google Flow",
        "Flow",
        "Antigravity",
        "Codex"
    ]

    static func isDefaultAllowed(bundleID: String?, appName: String?) -> Bool {
        if let bid = bundleID, defaultIdentifiers.contains(where: { $0.caseInsensitiveCompare(bid) == .orderedSame }) {
            return true
        }
        if let name = appName, defaultNameKeywords.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
            return true
        }
        return false
    }
}

enum PeekOriginalKey: String {
    case option
    case control
    var title: String { self == .option ? "左 Option 键" : "Control 键" }
}

enum AIProvider: String {
    case doubao
    case codebuddy
    var title: String { self == .doubao ? "豆包 API（直连极速）" : "CodeBuddy（命令行备用）" }
}

enum AppTheme: String { case refinedLight, techDark
    var title: String { self == .refinedLight ? "简洁精致" : "深色科技" }
}
final class AppSettings {
    static let shared = AppSettings()
    private let defaults: UserDefaults
    var changed: (() -> Void)?
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var parallelGeneration: Bool {
        get { defaults.object(forKey: "parallelGeneration") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "parallelGeneration"); changed?() }
    }
    var modelId: String {
        get { defaults.string(forKey: "selectedModelId") ?? "hy3" }
        set { defaults.set(newValue, forKey: "selectedModelId"); changed?() }
    }
    var models: [String] {
        get { defaults.stringArray(forKey: "modelCatalog") ?? ["hy3"] }
        set { defaults.set(newValue, forKey: "modelCatalog"); changed?() }
    }
    var theme: AppTheme {
        get { AppTheme(rawValue: defaults.string(forKey: "themeId") ?? "") ?? .refinedLight }
        set { defaults.set(newValue.rawValue, forKey: "themeId"); changed?() }
    }
    func shortcut(_ mode: TaskMode) -> (key: UInt32, modifiers: UInt32) {
        let name = mode.rawValue
        return (UInt32(defaults.object(forKey: name + "Key") as? Int ?? (mode == .translation ? 2 : 14)), UInt32(defaults.object(forKey: name + "Modifiers") as? Int ?? 0x0800))
    }
    func saveShortcut(_ mode: TaskMode, key: UInt32, modifiers: UInt32) {
        defaults.set(Int(key), forKey: mode.rawValue + "Key")
        defaults.set(Int(modifiers), forKey: mode.rawValue + "Modifiers")
    }

    // MARK: - 实时界面翻译配置（启用应用名单）

    private var customLiveEnabledApps: Set<String> {
        get { Set(defaults.stringArray(forKey: "liveEnabledApps") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "liveEnabledApps"); changed?() }
    }

    private var customLiveDisabledApps: Set<String> {
        get { Set(defaults.stringArray(forKey: "liveDisabledApps") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "liveDisabledApps"); changed?() }
    }

    private func appKey(bundleID: String?, appName: String?) -> String? {
        if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
            return bid.lowercased()
        }
        if let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "name:" + name.lowercased()
        }
        return nil
    }

    func isLiveAppEnabled(bundleID: String?, appName: String?) -> Bool {
        guard let key = appKey(bundleID: bundleID, appName: appName) else { return false }
        if customLiveDisabledApps.contains(key) { return false }
        if customLiveEnabledApps.contains(key) { return true }
        return LiveAppAllowlist.isDefaultAllowed(bundleID: bundleID, appName: appName)
    }

    var peekOriginalKey: PeekOriginalKey {
        get { PeekOriginalKey(rawValue: defaults.string(forKey: "livePeekOriginalKey") ?? "") ?? .option }
        set { defaults.set(newValue.rawValue, forKey: "livePeekOriginalKey"); changed?() }
    }

    /// 实时模式在线 AI 精译开关（按需求默认关闭，开启后对陌生英文做整窗合批精译）
    var liveOnlineAIEnabled: Bool {
        get { defaults.object(forKey: "liveOnlineAIEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "liveOnlineAIEnabled"); changed?() }
    }

    // MARK: - 豆包（火山方舟）直连 API 配置

    var aiProvider: AIProvider {
        get {
            if let raw = defaults.string(forKey: "aiProvider"), let parsed = AIProvider(rawValue: raw) {
                return parsed
            }
            return .doubao
        }
        set { defaults.set(newValue.rawValue, forKey: "aiProvider"); changed?() }
    }

    var doubaoAPIKey: String {
        get { defaults.string(forKey: "doubaoAPIKey") ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "doubaoAPIKey"); changed?() }
    }

    var effectiveDoubaoAPIKey: String {
        let saved = doubaoAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !saved.isEmpty { return saved }
        return (ProcessInfo.processInfo.environment["ARK_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var doubaoModelId: String {
        get {
            let saved = (defaults.string(forKey: "doubaoModelId") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return saved.isEmpty ? "doubao-seed-2-1-lite-260915" : saved
        }
        set {
            let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(cleaned.isEmpty ? "doubao-seed-2-1-lite-260915" : cleaned, forKey: "doubaoModelId")
            changed?()
        }
    }

    var doubaoBaseURL: String {
        get {
            let saved = (defaults.string(forKey: "doubaoBaseURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return saved.isEmpty ? "https://ark.cn-beijing.volces.com/api/v3" : saved
        }
        set {
            let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(cleaned.isEmpty ? "https://ark.cn-beijing.volces.com/api/v3" : cleaned, forKey: "doubaoBaseURL")
            changed?()
        }
    }

    func saveVerifiedDoubao(key: String, model: String) {
        defaults.set(key, forKey: "doubaoAPIKey")
        defaults.set(model, forKey: "doubaoModelId")
        defaults.set(AIProvider.doubao.rawValue, forKey: "aiProvider")
        changed?()
    }

    var isDoubaoReady: Bool {
        aiProvider == .doubao && !effectiveDoubaoAPIKey.isEmpty
    }

    /// 当前生效引擎展示的模型 ID 与下拉列表（豆包就绪时自动显示豆包模型，否则显示 CodeBuddy 模型）
    var activeModelId: String {
        isDoubaoReady ? doubaoModelId : modelId
    }

    var activeModels: [String] {
        if isDoubaoReady {
            var list = ["doubao-seed-2-1-lite-260915", "doubao-seed-2-1-pro-260915", "doubao-1-5-lite-32k-250115"]
            if !list.contains(doubaoModelId) { list.insert(doubaoModelId, at: 0) }
            return list
        }
        var list = models
        if !list.contains(modelId) { list.insert(modelId, at: 0) }
        return list
    }

    func selectActiveModel(_ id: String) {
        if isDoubaoReady {
            doubaoModelId = id
        } else {
            modelId = id
        }
    }

    func setLiveAppEnabled(_ enabled: Bool, bundleID: String?, appName: String?) {
        guard let key = appKey(bundleID: bundleID, appName: appName) else { return }
        var en = customLiveEnabledApps
        var dis = customLiveDisabledApps
        if enabled {
            dis.remove(key)
            en.insert(key)
        } else {
            en.remove(key)
            dis.insert(key)
        }
        defaults.set(Array(en).sorted(), forKey: "liveEnabledApps")
        defaults.set(Array(dis).sorted(), forKey: "liveDisabledApps")
        changed?()
    }
}
