import Foundation

public enum DeyeAPIError: LocalizedError {
    case invalidCredentials(String)
    case unauthorized
    case serverError(String)
    case requestError(statusCode: Int, message: String)
    case invalidResponse
    case decodingError(String)
    case networkError(Error)

    public var errorDescription: String? {
        switch self {
        case .invalidCredentials(let msg):
            return "Kimlik doğrulama hatası: \(msg)"
        case .unauthorized:
            return "Oturum süresi doldu (401 Unauthorized)"
        case .serverError(let msg):
            return "Deye Sunucu Hatası: \(msg)"
        case .requestError(let statusCode, let message):
            return "İstek hatası (HTTP \(statusCode)): \(message)"
        case .invalidResponse:
            return "Sunucudan geçersiz veri alındı"
        case .decodingError(let detail):
            return "Sunucu yanıtı okunamadı: \(detail)"
        case .networkError(let err):
            return "Ağ hatası: \(err.localizedDescription)"
        }
    }
}

public actor DeyeAPI: DeyeAPIClient {
    public static let shared = DeyeAPI(configuration: DeyeAPI.makeDefaultConfiguration())

    private enum Endpoint {
        case token
        case stationList
        case stationLatest
    }

    private static let maxErrorMessageLength = 200

    /// Page size requested from `station/list` (unchanged from the original single-page call).
    private static let stationListPageSize = 50
    /// Maximum pages fetched by one `listStations` call (20 × 50 = 1000 stations).
    /// Caps request cost when the server total is wrong or a page keeps repeating.
    private static let stationListMaxPages = 20

    private var baseURL: URL = DeyeDataCenter.europe.resolvedURL ?? URL(string: "https://eu1-developer.deyecloud.com/v1.0/")!
    private let session: URLSession

    /// Creates an API client backed by a custom configuration, for example a
    /// `URLSessionConfiguration` with a `URLProtocol` stub in hermetic tests.
    init(configuration: URLSessionConfiguration) {
        self.session = URLSession(configuration: configuration)
    }

    private static func makeDefaultConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25.0
        config.timeoutIntervalForResource = 30.0
        return config
    }

    /// Sets the active data center for API calls. Throws a `DeyeDataCenterValidationError`
    /// and leaves the current base URL unchanged when the endpoint is invalid.
    public func setDataCenter(_ dataCenter: DeyeDataCenter) throws {
        switch dataCenter.validationResult {
        case .success(let url):
            self.baseURL = url
        case .failure(let error):
            throw error
        }
    }

    /// Sets the base URL directly
    public func setBaseURL(_ url: URL) {
        self.baseURL = url
    }

    /// Returns the current active base URL
    public func currentBaseURL() -> URL {
        return self.baseURL
    }

    /// Obtains an access token and its lifetime from Deye Cloud API, optionally targeting a specific base URL
    public func fetchToken(
        appId: String,
        appSecret: String,
        emailOrUsername: String,
        rawPassword: String,
        targetBaseURL: URL? = nil
    ) async throws -> AccessToken {
        let effectiveBaseURL = targetBaseURL ?? self.baseURL
        guard var components = URLComponents(url: effectiveBaseURL.appendingPathComponent("account/token"), resolvingAgainstBaseURL: true) else {
            throw DeyeAPIError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "appId", value: appId)
        ]

        guard let url = components.url else {
            throw DeyeAPIError.invalidResponse
        }

        let trimmedLogin = emailOrUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmail = trimmedLogin.contains("@")
        let hashedPassword = CryptoHelper.sha256Hex(rawPassword)

        let requestBody = TokenRequest(
            appSecret: appSecret,
            email: isEmail ? trimmedLogin : nil,
            username: isEmail ? nil : trimmedLogin,
            password: hashedPassword
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(requestBody)

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw DeyeAPIError.invalidResponse
            }

            try Self.validate(statusCode: httpResponse.statusCode, data: data, endpoint: .token)

            let tokenResponse = try Self.decode(TokenResponse.self, from: data)

            guard tokenResponse.success == true else {
                let fallback = "Kimlik bilgileri reddedildi (HTTP \(httpResponse.statusCode))"
                let msg = Self.sanitizedServerMessage(tokenResponse.msg) ?? fallback
                throw DeyeAPIError.invalidCredentials(msg)
            }

            guard let cleanToken = Self.cleanAccessToken(tokenResponse.accessToken) else {
                throw DeyeAPIError.decodingError("yanıtta erişim anahtarı eksik veya geçersiz")
            }

            self.baseURL = effectiveBaseURL
            return AccessToken(value: cleanToken, expiresIn: TokenExpiry.parseExpiresIn(tokenResponse.expiresIn))
        } catch let err as DeyeAPIError {
            throw err
        } catch {
            throw DeyeAPIError.networkError(error)
        }
    }

    /// Fetches the list of stations associated with the user account, paging through
    /// `station/list` until every station is collected.
    ///
    /// Page 1 is requested with `stationListPageSize`; further pages are requested while
    /// the number of unique stations collected is below the total reported by page 1.
    /// Paging stops early on an empty or short page, when `total` is missing on page 1
    /// (the first page is treated as the whole list), or once `stationListMaxPages` pages
    /// have been fetched. That bounds the request count when the server total is wrong or
    /// a page repeats. A single-page account still makes exactly one request.
    ///
    /// Items are deduplicated by `resolvedId` while preserving server order and keeping the
    /// first occurrence; items without a resolved id cannot be matched and are kept. Only
    /// kept items count toward `total`, so a cross-page overlap (stations shifting between
    /// page requests) cannot end paging before the missing tail has been fetched.
    /// A total smaller than the items returned never drops items, and a repeated `total` on
    /// later pages is ignored in favor of page 1's value.
    ///
    /// Failures on any page propagate as-is: `.unauthorized` lets `TokenCoordinator` refresh
    /// the token and retry the whole call, and other errors surface instead of silently
    /// replacing the account's station list with a truncated one.
    public func listStations(token: String) async throws -> [StationItem] {
        var stations: [StationItem] = []
        var seenIds = Set<Int64>()
        var expectedTotal: Int?
        var page = 1

        while page <= Self.stationListMaxPages {
            let response = try await fetchStationPage(token: token, page: page, size: Self.stationListPageSize)
            let items = response.stationList ?? []
            if page == 1 {
                expectedTotal = response.total
            }
            guard !items.isEmpty else { break }

            for item in items {
                if let id = item.resolvedId, !seenIds.insert(id).inserted {
                    continue
                }
                stations.append(item)
            }

            guard let expectedTotal else {
                // No server total: treat page 1 as the whole list, matching the single-request behavior.
                break
            }
            // Count kept (unique) stations, not raw page items: a cross-page overlap must not
            // stop paging while some of the total stations are still missing.
            if stations.count >= expectedTotal {
                break
            }
            if items.count < Self.stationListPageSize {
                break
            }
            page += 1
        }

        return stations
    }

    private func fetchStationPage(token: String, page: Int, size: Int) async throws -> StationListResponse {
        let url = baseURL.appendingPathComponent("station/list")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let requestBody = StationListRequest(page: page, size: size)
        request.httpBody = try JSONEncoder().encode(requestBody)

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw DeyeAPIError.invalidResponse
            }

            try Self.validate(statusCode: httpResponse.statusCode, data: data, endpoint: .stationList)

            let listResponse = try Self.decode(StationListResponse.self, from: data)
            if listResponse.success == false {
                let msg = Self.sanitizedServerMessage(listResponse.msg) ?? "İstasyon listesi alınamadı"
                throw DeyeAPIError.serverError(msg)
            }

            return listResponse
        } catch let err as DeyeAPIError {
            throw err
        } catch {
            throw DeyeAPIError.networkError(error)
        }
    }

    /// Fetches real-time telemetry metrics for a given station ID
    public func fetchStationLatest(token: String, stationId: Int64) async throws -> StationLatestResponse {
        let url = baseURL.appendingPathComponent("station/latest")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let requestBody = StationLatestRequest(stationId: stationId)
        request.httpBody = try JSONEncoder().encode(requestBody)

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw DeyeAPIError.invalidResponse
            }

            try Self.validate(statusCode: httpResponse.statusCode, data: data, endpoint: .stationLatest)

            let latestResponse = try Self.decode(StationLatestResponse.self, from: data)
            if latestResponse.success == false {
                let msg = Self.sanitizedServerMessage(latestResponse.msg) ?? "Anlık veri alınamadı"
                throw DeyeAPIError.serverError(msg)
            }

            return latestResponse
        } catch let err as DeyeAPIError {
            throw err
        } catch {
            throw DeyeAPIError.networkError(error)
        }
    }

    // MARK: - HTTP status and error mapping

    /// Validates the HTTP status before any response body is decoded. Only 2xx
    /// responses reach the success-decoding path; 401 always maps to `.unauthorized`
    /// so `TokenCoordinator` can refresh the token and retry once.
    private static func validate(statusCode: Int, data: Data, endpoint: Endpoint) throws {
        if (200..<300).contains(statusCode) {
            return
        }
        if statusCode == 401 {
            throw DeyeAPIError.unauthorized
        }

        let serverMessage = errorMessage(from: data)

        if (400..<500).contains(statusCode) {
            if endpoint == .token, statusCode == 400 || statusCode == 403 {
                let fallback = "Kimlik bilgileri veya uygulama yetkisi reddedildi (HTTP \(statusCode))"
                throw DeyeAPIError.invalidCredentials(serverMessage ?? fallback)
            }
            throw DeyeAPIError.requestError(
                statusCode: statusCode,
                message: serverMessage ?? requestFallbackMessage(for: statusCode)
            )
        }

        if (500..<600).contains(statusCode) {
            let fallback = "Sunucu geçici bir hata döndürdü (HTTP \(statusCode))"
            throw DeyeAPIError.serverError(serverMessage ?? fallback)
        }

        throw DeyeAPIError.invalidResponse
    }

    private static func requestFallbackMessage(for statusCode: Int) -> String {
        switch statusCode {
        case 403:
            return "Bu işlem için yetkiniz yok"
        case 404:
            return "İstenen kaynak bulunamadı"
        case 408:
            return "İstek zaman aşımına uğradı"
        case 429:
            return "Çok fazla istek gönderildi"
        default:
            return "Sunucu isteği reddetti"
        }
    }

    /// Extracts a user-safe error message: a JSON `msg` or `message` field when
    /// present, otherwise a short plain-text snippet. HTML and other markup bodies
    /// are ignored so raw server pages are never shown to the user.
    private static func errorMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }

        if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            guard let dictionary = object as? [String: Any] else { return nil }
            // A success-shaped body paired with an error status is not an error
            // message; use the status-based fallback instead of "success".
            if dictionary["success"] as? Bool == true {
                return nil
            }
            for key in ["msg", "message"] {
                if let message = sanitizedServerMessage(dictionary[key] as? String) {
                    return message
                }
            }
            return nil
        }

        guard let raw = String(data: data, encoding: .utf8),
              let snippet = sanitizedServerMessage(raw) else {
            return nil
        }
        return snippet
    }

    /// Applies the same sanitization rules to both HTTP error bodies and
    /// `success: false` response messages before they reach user-facing errors.
    private static func sanitizedServerMessage(_ raw: String?) -> String? {
        guard let raw,
              let message = sanitizedMessage(raw),
              !looksLikeMarkup(message) else {
            return nil
        }
        return message
    }

    private static func cleanAccessToken(_ raw: String?) -> String? {
        guard var token = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        if token.lowercased().hasPrefix("bearer ") {
            token = String(token.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if token.caseInsensitiveCompare("Bearer") == .orderedSame {
            token = ""
        }
        return token.isEmpty ? nil : token
    }

    private static func sanitizedMessage(_ raw: String) -> String? {
        let collapsed = raw
            .components(separatedBy: .controlCharacters)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count > maxErrorMessageLength {
            let end = collapsed.index(collapsed.startIndex, offsetBy: maxErrorMessageLength)
            return String(collapsed[..<end]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return collapsed
    }

    private static func looksLikeMarkup(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("<") { return true }
        return trimmed.contains("<!doctype html")
            || trimmed.contains("<html")
            || trimmed.contains("<head")
            || trimmed.contains("<body")
            || trimmed.contains("<script")
            || trimmed.contains("</")
    }

    // MARK: - Decoding

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch let error as DecodingError {
            throw DeyeAPIError.decodingError(decodingDetail(for: error))
        } catch {
            throw DeyeAPIError.decodingError("geçersiz yanıt biçimi")
        }
    }

    private static func decodingDetail(for error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            return "beklenen alan eksik: \(fieldPath(context.codingPath + [key]))"
        case .typeMismatch(_, let context):
            return "alan türü beklenenden farklı: \(fieldPath(context.codingPath))"
        case .valueNotFound(_, let context):
            return "alan değeri eksik: \(fieldPath(context.codingPath))"
        case .dataCorrupted(let context):
            if context.codingPath.isEmpty {
                return "geçersiz JSON yanıtı"
            }
            return "geçersiz alan değeri: \(fieldPath(context.codingPath))"
        @unknown default:
            return "geçersiz yanıt biçimi"
        }
    }

    private static func fieldPath(_ codingPath: [CodingKey]) -> String {
        let path = codingPath
            .map { $0.intValue.map(String.init) ?? $0.stringValue }
            .filter { !$0.isEmpty }
            .joined(separator: ".")
        return path.isEmpty ? "kök" : path
    }

    /// Normalizes Deye epoch timestamps which may come as floating point seconds
    public static func normalizeEpoch(_ raw: Double?) -> Int64? {
        guard let raw = raw, raw > 0 else { return nil }
        let asLong = Int64(raw)
        // If it's less than 10 billion, it's in seconds -> convert to milliseconds
        return asLong < 10_000_000_000 ? asLong * 1000 : asLong
    }
}
