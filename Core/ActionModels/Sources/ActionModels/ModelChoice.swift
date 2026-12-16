import Foundation
import StardiveProtocol

/// These identifiers are stored on the device. Display copy and provider model IDs may change.
public enum ModelChoice: String, CaseIterable, Sendable {
    case astraHigh, deepSeekFlash, terraPriority, deepSeekThenTerra
    case inkling, terra, flashLite, inklingThenTerra

    public enum Provider: String, Sendable {
        case openrouter, cerebras, gmi

        public var title: String {
            switch self {
            case .openrouter: "OpenRouter"
            case .cerebras: "Cerebras"
            case .gmi: "GMI Cloud"
            }
        }
    }

    public var providers: [Provider] {
        switch self {
        case .astraHigh, .deepSeekFlash, .terraPriority, .deepSeekThenTerra: [.openrouter]
        case .inkling: [.cerebras]
        case .terra, .flashLite: [.gmi]
        case .inklingThenTerra: [.cerebras, .gmi]
        }
    }

    public var title: String {
        switch self {
        case .astraHigh: "GPT-6.3 Astra (high)"
        case .deepSeekFlash: "DeepSeek V4.1 Flash"
        case .terraPriority: "GPT-6.1 Terra"
        case .deepSeekThenTerra: "DeepSeek with Terra fallback"
        case .inkling: "Inkling 2 Small"
        case .terra: "GPT-6.1 Terra"
        case .flashLite: "Gemini 3.5 Flash Lite"
        case .inklingThenTerra: "Inkling with Terra fallback"
        }
    }

    public static let defaultChoice = Self.astraHigh
    static let preferenceKey = "stardive.actionModel"

    /// A previously saved, unknown choice needs user input. Never rewrite it on launch.
    public static func saved(in defaults: UserDefaults = .standard) -> Self? {
        guard let value = defaults.object(forKey: preferenceKey) else { return defaultChoice }
        return (value as? String).flatMap(Self.init(rawValue:))
    }

    public func save(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.preferenceKey)
    }

    public struct MissingKey: LocalizedError, Equatable {
        public let provider: Provider
        public var errorDescription: String? {
            "Add a \(provider.title) key or choose a different model in Setup."
        }
    }

    /// Resolve only the selected route, once per session. Decorate each individual request
    /// for logging, including requests made by the two explicitly selected fallback routes.
    public func makeModel(
        key: (Provider) -> String?,
        decorate: (ChatCompletionsActionModel) -> any ActionModel = { $0 }
    ) throws -> any ActionModel {
        func required(_ provider: Provider) throws -> String {
            guard let value = key(provider)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { throw MissingKey(provider: provider) }
            return value
        }

        switch self {
        case .astraHigh:
            return try decorate(.astraHigh(apiKey: required(.openrouter)))
        case .deepSeekFlash, .deepSeekThenTerra:
            let token = try required(.openrouter)
            let primary = RetryingActionModel(decorate(.deepSeekFlash(apiKey: token)))
            guard self == .deepSeekThenTerra else { return primary }
            return FallbackActionModel(primary: primary, secondary: decorate(.terraFast(apiKey: token)))
        case .terraPriority:
            return try decorate(.terraFast(apiKey: required(.openrouter)))
        case .inkling, .inklingThenTerra:
            let primary = try RetryingActionModel(decorate(.inkling(apiKey: required(.cerebras))))
            guard self == .inklingThenTerra else { return primary }
            return try FallbackActionModel(primary: primary, secondary: decorate(.terra(apiKey: required(.gmi))))
        case .terra:
            return try decorate(.terra(apiKey: required(.gmi)))
        case .flashLite:
            return try decorate(.flashLite(apiKey: required(.gmi)))
        }
    }
}
