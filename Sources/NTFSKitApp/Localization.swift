import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zh = "zh"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system:
            return AppL10n.t(zh: "跟随系统", en: "Follow System")
        case .zh:
            return "简体中文"
        case .en:
            return "English"
        }
    }
}

/// 轻量级本地化工具：默认跟随 macOS 系统语言，支持在 App 设置中手动切换中/英文
public enum AppL10n {
    private static let storageKey = "NTFSKitPro.AppLanguage"

    public static var currentLanguage: AppLanguage {
        get {
            guard let raw = UserDefaults.standard.string(forKey: storageKey),
                  let lang = AppLanguage(rawValue: raw) else {
                return .system
            }
            return lang
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
        }
    }

    public static var isChinese: Bool {
        switch currentLanguage {
        case .zh:
            return true
        case .en:
            return false
        case .system:
            guard let primary = Locale.preferredLanguages.first?.lowercased() else {
                return false
            }
            return primary.hasPrefix("zh")
        }
    }

    public static func t(zh: String, en: String) -> String {
        isChinese ? zh : en
    }
}

public struct AppErrorAlert: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let message: String
    public let suggestion: String?
    public let offerFullDiskAccessSettings: Bool
    public let staleMountPointToCleanup: String?

    public init(
        title: String,
        message: String,
        suggestion: String? = nil,
        offerFullDiskAccessSettings: Bool = false,
        staleMountPointToCleanup: String? = nil
    ) {
        self.title = title
        self.message = message
        self.suggestion = suggestion
        self.offerFullDiskAccessSettings = offerFullDiskAccessSettings
        self.staleMountPointToCleanup = staleMountPointToCleanup
    }
}
