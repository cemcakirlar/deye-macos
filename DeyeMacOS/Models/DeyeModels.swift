import Foundation

// MARK: - API DTO Models

public struct TokenRequest: Codable, Sendable {
    public let appSecret: String
    public let email: String?
    public let username: String?
    public let password: String // SHA256 hex string

    public init(appSecret: String, email: String? = nil, username: String? = nil, password: String) {
        self.appSecret = appSecret
        self.email = email
        self.username = username
        self.password = password
    }
}

public struct TokenResponse: Codable, Sendable {
    public let success: Bool?
    public let code: String?
    public let msg: String?
    public let accessToken: String?
    public let expiresIn: String?
    public let refreshToken: String?
}

/// A cleaned access token plus its lifetime in seconds, parsed from `TokenResponse.expiresIn`.
public struct AccessToken: Equatable, Sendable {
    public let value: String
    public let expiresIn: TimeInterval?

    public init(value: String, expiresIn: TimeInterval? = nil) {
        self.value = value
        self.expiresIn = expiresIn
    }
}

public struct StationListRequest: Codable, Sendable {
    public let page: Int
    public let size: Int

    public init(page: Int = 1, size: Int = 50) {
        self.page = page
        self.size = size
    }
}

public struct StationListResponse: Codable, Sendable {
    public let success: Bool?
    public let code: String?
    public let msg: String?
    public let total: Int?
    public let stationList: [StationItem]?
}

public struct StationItem: Codable, Identifiable, Hashable, Sendable {
    public let id: Int64?
    public let stationId: Int64?
    public let name: String?

    public var resolvedId: Int64? {
        stationId ?? id
    }

    public var displayName: String {
        name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name! : "Santral #\(resolvedId ?? 0)"
    }
}

public struct StationLatestRequest: Codable, Sendable {
    public let stationId: Int64

    public init(stationId: Int64) {
        self.stationId = stationId
    }
}

public struct StationLatestResponse: Codable, Sendable {
    public let success: Bool?
    public let code: String?
    public let msg: String?
    public let generationPower: Double?
    public let consumptionPower: Double?
    public let wirePower: Double?
    public let gridPower: Double?
    public let batteryPower: Double?
    public let batterySOC: Double?
    public let chargePower: Double?
    public let dischargePower: Double?
    public let lastUpdateTime: Double?

    enum CodingKeys: String, CodingKey {
        case success, code, msg
        case generationPower, consumptionPower, wirePower, gridPower, batteryPower
        case batterySOC
        case chargePower, dischargePower, lastUpdateTime
    }
}

// MARK: - Credentials

public struct Credentials: Codable, Equatable, Sendable {
    public var appId: String
    public var appSecret: String
    public var emailOrUsername: String
    public var password: String

    public init(appId: String, appSecret: String, emailOrUsername: String, password: String) {
        self.appId = appId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appSecret = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.emailOrUsername = emailOrUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    public var isValid: Bool {
        !appId.isEmpty && !appSecret.isEmpty && !emailOrUsername.isEmpty && !password.isEmpty
    }
}

// MARK: - Menu Bar Display Modes

public enum MenuBarDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case solarAndBattery = "solar_and_battery"
    case solarOnly = "solar_only"
    case fullSummary = "full_summary"
    case iconOnly = "icon_only"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .solarAndBattery:
            return "Güneş ve Batarya (☀️ + 🔋)"
        case .solarOnly:
            return "Sadece Güneş (☀️)"
        case .fullSummary:
            return "Tam Özet (☀️ + 🔋 + 🏠 + ⚡️)"
        case .iconOnly:
            return "Sadece İkon"
        }
    }
}

// MARK: - Data Center URL Validation

/// Reasons a data-center endpoint is rejected before it is saved or used.
public enum DeyeDataCenterValidationError: LocalizedError, Equatable, Sendable {
    case empty
    case unsupportedScheme
    case malformedURL
    case credentialsNotAllowed
    case missingHost
    case invalidPort
    case queryOrFragmentNotAllowed
    case invalidPath

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Veri merkezi adresi boş olamaz."
        case .unsupportedScheme:
            return "Yalnızca HTTPS kullanılabilir. Adres https:// ile başlamalıdır."
        case .malformedURL:
            return "Sunucu adresi geçersiz. Örnek: https://sunucu.deyecloud.com/v1.0/"
        case .credentialsNotAllowed:
            return "Sunucu adresi kullanıcı adı veya parola içeremez."
        case .missingHost:
            return "Sunucu adı (host) eksik. Örnek: https://sunucu.deyecloud.com/v1.0/"
        case .invalidPort:
            return "Sunucu portu 1 ile 65535 arasında olmalıdır."
        case .queryOrFragmentNotAllowed:
            return "Sunucu adresi sorgu (?...) veya parça (#...) içeremez."
        case .invalidPath:
            return "Sunucu adresi /v1.0/ yoluyla bitmelidir. Örnek: https://sunucu.deyecloud.com/v1.0/"
        }
    }
}

/// Validates Deye OpenAPI base URLs (`https://<host>/v1.0/`).
public enum DeyeDataCenterURLValidator {
    /// Required API root path for Deye OpenAPI v1.0.
    public static let apiPath = "/v1.0/"

    /// Validates a raw user-supplied endpoint and returns the normalized URL.
    ///
    /// Rules: surrounding whitespace is trimmed; the scheme must be HTTPS
    /// (case-insensitive); the host must be non-empty; embedded credentials,
    /// query strings, fragments, and out-of-range ports are rejected; the path
    /// must be `/v1.0` or `/v1.0/`. The returned URL uses the lowercase `https`
    /// scheme, a lowercase host, and the `/v1.0/` path.
    public static func validate(_ raw: String) -> Result<URL, DeyeDataCenterValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }
        guard var components = URLComponents(string: trimmed) else {
            return .failure(.malformedURL)
        }
        guard components.scheme?.lowercased() == "https" else {
            return .failure(.unsupportedScheme)
        }
        guard components.user == nil, components.password == nil else {
            return .failure(.credentialsNotAllowed)
        }
        guard let host = components.host, !host.isEmpty else {
            return .failure(.missingHost)
        }
        guard host.rangeOfCharacter(from: .controlCharacters) == nil,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return .failure(.malformedURL)
        }
        // Inspect the raw authority: `components.port` is nil both when no port is
        // given and when the port number overflows `Int`, so relying on it alone
        // would let values like `:999999999999999999999` through.
        if let explicitPort = explicitPortText(in: trimmed) {
            guard let port = Int(explicitPort),
                  (1...65535).contains(port),
                  components.port == port else {
                return .failure(.invalidPort)
            }
            components.port = port
        } else if components.port != nil {
            return .failure(.invalidPort)
        }
        guard components.query == nil, components.fragment == nil else {
            return .failure(.queryOrFragmentNotAllowed)
        }
        guard components.path == "/v1.0" || components.path == apiPath else {
            return .failure(.invalidPath)
        }

        components.scheme = "https"
        components.host = host.lowercased()
        components.path = apiPath
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil

        guard let url = components.url else {
            return .failure(.malformedURL)
        }
        return .success(url)
    }

    /// Extracts the explicit port text from the raw authority, if one is present.
    ///
    /// Stops at the path, query, or fragment delimiter and skips any userinfo
    /// (`@`) and IPv6 bracket literal so colons inside them are not mistaken
    /// for a port separator.
    private static func explicitPortText(in rawURL: String) -> String? {
        guard let schemeSeparator = rawURL.range(of: "://") else { return nil }
        let afterScheme = rawURL[schemeSeparator.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        var authority = afterScheme[..<authorityEnd]

        if let at = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: at)...]
        }
        if authority.hasPrefix("[") {
            guard let closingBracket = authority.firstIndex(of: "]") else { return nil }
            let remainder = authority[authority.index(after: closingBracket)...]
            guard remainder.hasPrefix(":") else { return nil }
            return String(remainder.dropFirst())
        }
        guard let colon = authority.lastIndex(of: ":") else { return nil }
        return String(authority[authority.index(after: colon)...])
    }
}

extension DeyeDataCenter {
    /// Validation result for this endpoint.
    public var validationResult: Result<URL, DeyeDataCenterValidationError> {
        DeyeDataCenterURLValidator.validate(apiURL)
    }

    /// Validation failure for this endpoint, if any.
    public var validationError: DeyeDataCenterValidationError? {
        if case .failure(let error) = validationResult {
            return error
        }
        return nil
    }

    /// Resolved, normalized URL, or nil when the endpoint fails validation.
    public var resolvedURL: URL? {
        try? validationResult.get()
    }

    /// Copy with a validated, normalized `apiURL`, or nil when the endpoint is invalid.
    public func normalized() -> DeyeDataCenter? {
        guard case .success(let url) = validationResult else { return nil }
        return DeyeDataCenter(id: id, name: name, apiURL: url.absoluteString, isCustom: isCustom)
    }

    /// Builds a validated custom data center from raw user input.
    public static func makeCustom(from raw: String) -> Result<DeyeDataCenter, DeyeDataCenterValidationError> {
        DeyeDataCenterURLValidator.validate(raw).map { url in
            DeyeDataCenter(
                id: "custom",
                name: "Özel (\(url.absoluteString))",
                apiURL: url.absoluteString,
                isCustom: true
            )
        }
    }
}

// MARK: - Data Centers

public struct DeyeDataCenter: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    public var apiURL: String
    public var isCustom: Bool

    public init(id: String, name: String, apiURL: String, isCustom: Bool = false) {
        self.id = id
        self.name = name
        self.apiURL = apiURL.hasSuffix("/") ? apiURL : apiURL + "/"
        self.isCustom = isCustom
    }

    /// Official known Deye Cloud data centers
    public static let europe = DeyeDataCenter(
        id: "eu",
        name: "Avrupa, Türkiye ve Afrika (eu1)",
        apiURL: "https://eu1-developer.deyecloud.com/v1.0/"
    )

    public static let americas = DeyeDataCenter(
        id: "am",
        name: "Kuzey ve Güney Amerika (us1)",
        apiURL: "https://us1-developer.deyecloud.com/v1.0/"
    )

    public static let india = DeyeDataCenter(
        id: "india",
        name: "Hindistan (india)",
        apiURL: "https://india-developer.deyecloud.com/v1.0/"
    )

    public static let custom = DeyeDataCenter(
        id: "custom",
        name: "Özel / Yeni Veri Merkezi (Custom URL)",
        apiURL: "https://",
        isCustom: true
    )

    public static let defaults: [DeyeDataCenter] = [
        .europe,
        .americas,
        .india,
        .custom
    ]
}
