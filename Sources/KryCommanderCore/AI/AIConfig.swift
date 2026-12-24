import Foundation

/// Errors of the AI layer. Payloads never contain the API key (the loop redacts provider/transport text).
public enum AIError: Error, Sendable, Equatable {
    case disabled, noKey, noRoots, badModel
    case invalidBaseURL(String)
    case transport(String)
    case http(Int)
    case provider(String)
    case badResponse, responseTooLarge

    public var kind: String {
        switch self {
        case .disabled: "disabled"
        case .noKey: "noKey"
        case .noRoots: "noRoots"
        case .badModel: "badModel"
        case .invalidBaseURL: "invalidBaseURL"
        case .transport: "transport"
        case .http: "http"
        case .provider: "provider"
        case .badResponse: "badResponse"
        case .responseTooLarge: "responseTooLarge"
        }
    }
    public var localizationKey: String { "ai.error.\(kind)" }
    public static let allLocalizationKeys = ["disabled", "noKey", "noRoots", "badModel", "invalidBaseURL", "transport",
                                             "http", "provider", "badResponse", "responseTooLarge"].map { "ai.error.\($0)" }
    /// Text for the `%@` of the localized message.
    public var subject: String {
        switch self {
        case .invalidBaseURL(let s), .transport(let s), .provider(let s): s
        case .http(let c): String(c)
        default: ""
        }
    }
}

public enum AIProviderKind: Sendable, Codable, Equatable {
    case openAICompatible(baseURL: URL, model: String)
    case anthropic(baseURL: URL, model: String)

    public var baseURL: URL {
        switch self { case .openAICompatible(let u, _), .anthropic(let u, _): u }
    }
    public var model: String {
        switch self { case .openAICompatible(_, let m), .anthropic(_, let m): m }
    }
}

/// M4-AC-01: off by default; the Codable form has no key field (the key lives in the Keychain only).
public struct AIConfig: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var provider: AIProviderKind
    public var approvedRoots: [URL]

    public init(enabled: Bool = false,
                provider: AIProviderKind = .openAICompatible(baseURL: URL(string: "https://api.openai.com/v1")!, model: "gpt-4o-mini"),
                approvedRoots: [URL] = []) {
        self.enabled = enabled; self.provider = provider; self.approvedRoots = approvedRoots
    }

    /// https always; plain http only for `localhost` / `127.0.0.1` (exact host, no credentials in the URL).
    public static func checkBaseURL(_ url: URL) throws(AIError) {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), url.user == nil, url.password == nil else {
            throw .invalidBaseURL(url.absoluteString)
        }
        if scheme == "https" { return }
        if scheme == "http", host == "localhost" || host == "127.0.0.1" { return }
        throw .invalidBaseURL(url.absoluteString)
    }

    public func validate() throws(AIError) {
        try Self.checkBaseURL(provider.baseURL)
        if provider.model.trimmingCharacters(in: .whitespaces).isEmpty { throw .badModel }
    }

    /// The gate in front of every network call: enabled, valid endpoint, at least one approved root.
    public func requireReady() throws(AIError) {
        guard enabled else { throw .disabled }
        try validate()
        if approvedRoots.isEmpty { throw .noRoots }
    }
}
