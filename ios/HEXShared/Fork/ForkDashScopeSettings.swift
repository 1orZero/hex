import Foundation
import Security

/// The Qwen (Alibaba Cloud Model Studio, DashScope Beijing) provider's settings, in the App
/// Group so the keyboard reads them too. The API key lives in the Keychain
/// (`ForkDashScopeKeychain`). Unchecked because UserDefaults is thread-safe but not marked
/// Sendable.
nonisolated struct ForkDashScopeSettings: @unchecked Sendable {
    static let providerName = "Qwen（阿里雲百煉）"
    static let defaultHost = "dashscope.aliyuncs.com"
    static let maxSuperWords = 50

    struct Fallback: Equatable {
        let reason: String
        let at: Date
    }

    private enum Key {
        static let enabled = "fork.dashscope.enabled"
        static let host = "fork.dashscope.host"
        static let language = "fork.dashscope.language"
        static let superWords = "fork.dashscope.superWords"
        static let vocabularyID = "fork.dashscope.vocabularyID"
        static let disfluencyRemoval = "fork.dashscope.disfluencyRemoval"
        static let model = "fork.dashscope.model"
        static let fallbackReason = "fork.dashscope.fallbackReason"
        static let fallbackAt = "fork.dashscope.fallbackAt"
        static let all = [enabled, host, language, superWords, vocabularyID, disfluencyRemoval, fallbackReason, fallbackAt, model]
    }

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) {
        self.defaults = defaults
    }

    /// Turning it on turns Dropline off: one dictation goes through one cloud service.
    var isEnabled: Bool {
        get { defaults?.bool(forKey: Key.enabled) ?? false }
        nonmutating set {
            if newValue { ForkDroplineSettings(defaults: defaults).isEnabled = false }
            defaults?.set(newValue, forKey: Key.enabled)
        }
    }

    /// The saved host; the default while none is saved; nil when the saved one isn't a Beijing
    /// DashScope host.
    var host: String? {
        get {
            guard let saved = defaults?.string(forKey: Key.host) else { return Self.defaultHost }
            let host = ForkDashScopeHost.normalized(saved)
            return ForkDashScopeHost.isBeijing(host) ? host : nil
        }
        nonmutating set { defaults?.set(newValue.map(ForkDashScopeHost.normalized), forKey: Key.host) }
    }

    /// Qwen transcribes this iPhone's dictations: no other speech engine runs for them unless
    /// Qwen's final text fails. Never reads the Keychain: the keyboard asks on every appearance.
    var isSelected: Bool { isEnabled && host != nil }

    var language: ForkDashScopeLanguage {
        get { defaults?.string(forKey: Key.language).flatMap(ForkDashScopeLanguage.init(rawValue:)) ?? .auto }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Key.language) }
    }

    var superWordsText: String {
        get { defaults?.string(forKey: Key.superWords) ?? "" }
        nonmutating set { defaults?.set(newValue, forKey: Key.superWords) }
    }

    /// Comma, full-width comma, enumeration comma or newline separated; trimmed, without
    /// duplicates, in order, at most `maxSuperWords`.
    var superWords: [String] { Self.superWords(from: superWordsText) }

    var vocabularyID: String {
        get { (defaults?.string(forKey: Key.vocabularyID) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        nonmutating set { defaults?.set(newValue, forKey: Key.vocabularyID) }
    }

    /// Unknown or unset values read as the stream, the default.
    var model: ForkDashScopeModel {
        get { defaults?.string(forKey: Key.model).flatMap(ForkDashScopeModel.init(rawValue:)) ?? .stream }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Key.model) }
    }

    var disfluencyRemoval: Bool {
        get { defaults?.bool(forKey: Key.disfluencyRemoval) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Key.disfluencyRemoval) }
    }

    var lastFallback: Fallback? {
        guard let reason = defaults?.string(forKey: Key.fallbackReason),
              let at = defaults?.object(forKey: Key.fallbackAt) as? Double else { return nil }
        return Fallback(reason: reason, at: Date(timeIntervalSince1970: at))
    }

    func recordFallback(_ reason: String, at date: Date) {
        defaults?.set(reason, forKey: Key.fallbackReason)
        defaults?.set(date.timeIntervalSince1970, forKey: Key.fallbackAt)
    }

    func clear() {
        for key in Key.all {
            defaults?.removeObject(forKey: key)
        }
    }

    static func superWords(from text: String) -> [String] {
        var seen: Set<String> = []
        var words: [String] = []
        for part in text.split(whereSeparator: { ",，、".contains($0) || $0.isNewline }) {
            let word = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            words.append(word)
            if words.count == maxSuperWords { break }
        }
        return words
    }
}

/// Which DashScope model transcribes a dictation. The stream sends audio while recording; the
/// batch model and Qwen3-ASR-Flash get the whole recording once it stops, so nothing shows while
/// recording.
nonisolated enum ForkDashScopeModel: String, CaseIterable, Sendable {
    case stream = "qwen-audio-3.1-asr-flash-message"
    case batch = "qwen-audio-3.1-asr-flash"
    case qwen3 = "qwen3-asr-flash"

    var title: String {
        switch self {
        case .stream: "Qwen-Audio 3.1 串流"
        case .batch: "Qwen-Audio 3.1 非即時"
        case .qwen3: "Qwen3-ASR-Flash"
        }
    }

    /// What the keyboard's typing log calls the engine.
    var engine: String {
        switch self {
        case .stream: ForkDashScopeRequests.engine
        case .batch: "Qwen-Audio 3.1 非即時 (keyboard)"
        case .qwen3: "Qwen3-ASR-Flash (keyboard)"
        }
    }
}

/// The recognition language hint. The streaming model only knows `zh` and `en`.
nonisolated enum ForkDashScopeLanguage: String, CaseIterable, Sendable {
    case auto
    case zh
    case yue
    case en

    var title: String {
        switch self {
        case .auto: "自動"
        case .zh: "國語"
        case .yue: "粵語"
        case .en: "英文"
        }
    }

    var streamHint: String? {
        switch self {
        case .zh, .en: rawValue
        case .auto, .yue: nil
        }
    }
}

nonisolated enum ForkDashScopeHost {
    /// Lowercased, without a scheme or a path.
    static func normalized(_ text: String) -> String {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://", "wss://", "ws://"] where host.hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        return host
    }

    /// `dashscope.aliyuncs.com` or a Beijing workspace host, `<workspace>.cn-beijing.maas.aliyuncs.com`.
    static func isBeijing(_ host: String) -> Bool {
        host.wholeMatch(of: /(?:dashscope|[a-z0-9-]+\.cn-beijing\.maas)\.aliyuncs\.com/) != nil
    }
}

/// Why saving the key or the host failed; `message` is what Settings shows.
nonisolated enum ForkDashScopeSetupError: Error, Equatable {
    case invalidHost
    case invalidKey
    case unavailable
    case keychain(OSStatus)

    var message: String {
        switch self {
        case .invalidHost: "這不是北京區域的 DashScope 主機"
        case .invalidKey: "金鑰無效"
        case .unavailable: "無法連線到 DashScope，請稍後再試"
        case .keychain(let status): "無法存入鑰匙圈（\(status)）"
        }
    }
}

/// Where the DashScope API key is kept.
nonisolated protocol ForkDashScopeSecretStore: Sendable {
    func apiKey() -> String?
    func saveAPIKey(_ key: String) throws
    func deleteAPIKey()
}

/// A generic password shared by the app and the keyboard through the App Group, which iOS
/// also treats as a keychain access group, so no keychain-access-groups entitlement is needed.
/// Readable after first unlock because the keyboard dictates on a locked iPhone.
nonisolated struct ForkDashScopeKeychain: ForkDashScopeSecretStore {
    static let service = "anomaly.hex.fork.dashscope"
    static let account = "api-key"

    func apiKey() -> String? {
        var item: CFTypeRef?
        var query = baseQuery(accessGroup: KeyboardBridge.appGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var status = SecItemCopyMatching(query as CFDictionary, &item)
        if Self.retriesWithoutAccessGroup(status) {
            query[kSecAttrAccessGroup as String] = nil
            status = SecItemCopyMatching(query as CFDictionary, &item)
        }
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveAPIKey(_ key: String) throws {
        deleteAPIKey()
        var item = baseQuery(accessGroup: KeyboardBridge.appGroup)
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        var status = SecItemAdd(item as CFDictionary, nil)
        if Self.retriesWithoutAccessGroup(status) {
            item[kSecAttrAccessGroup as String] = nil
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ForkDashScopeSetupError.keychain(status) }
    }

    func deleteAPIKey() {
        SecItemDelete(baseQuery(accessGroup: KeyboardBridge.appGroup) as CFDictionary)
        #if targetEnvironment(simulator)
        SecItemDelete(baseQuery(accessGroup: nil) as CFDictionary)
        #endif
    }

    private func baseQuery(accessGroup: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    /// An unsigned simulator build has no App Group entitlement, so the Keychain refuses the
    /// access group; it falls back to the app's own items there only.
    private static func retriesWithoutAccessGroup(_ status: OSStatus) -> Bool {
        #if targetEnvironment(simulator)
        return status == errSecMissingEntitlement
        #else
        return false
        #endif
    }
}
