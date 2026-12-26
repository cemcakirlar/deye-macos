import Foundation
import XCTest

private final class StubURLProtocol: URLProtocol {
    struct Stub {
        let statusCode: Int
        let headers: [String: String]
        let body: Data?
        let error: Error?

        static func json(_ statusCode: Int, _ body: String) -> Stub {
            Stub(
                statusCode: statusCode,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: Data(body.utf8),
                error: nil
            )
        }

        static func html(_ statusCode: Int, _ body: String) -> Stub {
            Stub(
                statusCode: statusCode,
                headers: ["Content-Type": "text/html; charset=utf-8"],
                body: Data(body.utf8),
                error: nil
            )
        }

        static func text(_ statusCode: Int, _ body: String) -> Stub {
            Stub(
                statusCode: statusCode,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data(body.utf8),
                error: nil
            )
        }

        static func empty(_ statusCode: Int) -> Stub {
            Stub(statusCode: statusCode, headers: [:], body: Data(), error: nil)
        }

        static func failure(_ error: Error) -> Stub {
            Stub(statusCode: 0, headers: [:], body: nil, error: error)
        }
    }

    private static let lock = NSLock()
    private static var handlers: [String: (URLRequest) -> Stub] = [:]

    static func register(host: String, handler: @escaping (URLRequest) -> Stub) {
        lock.lock()
        defer { lock.unlock() }
        handlers[host] = handler
    }

    static func unregister(host: String) {
        lock.lock()
        defer { lock.unlock() }
        handlers.removeValue(forKey: host)
    }

    private static func handler(for host: String) -> ((URLRequest) -> Stub)? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let handler = Self.handler(for: url.host ?? "") else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let stub = handler(request)
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        guard let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body = stub.body {
            client?.urlProtocol(self, didLoad: body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []

    func record(_ request: URLRequest) {
        lock.lock()
        stored.append(request)
        lock.unlock()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

final class DeyeAPITests: XCTestCase {
    private let tokenSuccessJSON = #"{"success":true,"code":"1000000","msg":"success","accessToken":"Bearer abc123","expiresIn":"3600"}"#
    private let stationListSuccessJSON = #"{"success":true,"code":"1000000","msg":"success","total":1,"stationList":[{"stationId":42,"name":"Roof"}]}"#
    private let stationLatestSuccessJSON = #"{"success":true,"code":"1000000","msg":"success","generationPower":1200.5,"batterySOC":76,"lastUpdateTime":1700000000}"#
    private let htmlServerError = "<!doctype html><html><head><title>500 Internal Server Error</title></head><body><h1>Oops</h1></body></html>"

    private var registeredHosts: [String] = []

    override func tearDown() {
        for host in registeredHosts {
            StubURLProtocol.unregister(host: host)
        }
        registeredHosts.removeAll()
        super.tearDown()
    }

    private func makeAPI(
        handler: @escaping (URLRequest) -> StubURLProtocol.Stub
    ) async -> (api: DeyeAPI, baseURL: URL) {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        registeredHosts.append(host)
        StubURLProtocol.register(host: host, handler: handler)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 5

        let api = DeyeAPI(configuration: configuration)
        let baseURL = URL(string: "https://\(host)/v1.0/")!
        await api.setBaseURL(baseURL)
        return (api, baseURL)
    }

    private func captureAPIError(
        _ operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> DeyeAPIError? {
        do {
            try await operation()
            XCTFail("Expected DeyeAPIError", file: file, line: line)
            return nil
        } catch let error as DeyeAPIError {
            return error
        } catch {
            XCTFail("Expected DeyeAPIError, got \(error)", file: file, line: line)
            return nil
        }
    }

    private func fetchToken(
        _ api: DeyeAPI,
        targetBaseURL: URL? = nil
    ) async throws -> AccessToken {
        try await api.fetchToken(
            appId: "app-id",
            appSecret: "app-secret",
            emailOrUsername: "user@example.com",
            rawPassword: "password",
            targetBaseURL: targetBaseURL
        )
    }

    // MARK: - Existing epoch normalization

    func testNormalizeEpochRejectsNilZeroAndNegativeValues() {
        XCTAssertNil(DeyeAPI.normalizeEpoch(nil))
        XCTAssertNil(DeyeAPI.normalizeEpoch(0))
        XCTAssertNil(DeyeAPI.normalizeEpoch(-1))
        XCTAssertNil(DeyeAPI.normalizeEpoch(-1_700_000_000))
    }

    func testNormalizeEpochConvertsSecondsToMilliseconds() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000.75), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1), 1_000)
    }

    func testNormalizeEpochKeepsMillisecondValuesUnchanged() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000_000), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(13_000_000_000), 13_000_000_000)
    }

    func testNormalizeEpochBoundaryAtTenBillion() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(9_999_999_999), 9_999_999_999_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(10_000_000_000), 10_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(10_000_000_001), 10_000_000_001)
    }

    // MARK: - Success paths

    func testFetchTokenSuccessDecodesTokenAndUpdatesBaseURL() async throws {
        let log = RequestLog()
        let (api, baseURL) = await makeAPI { request in
            log.record(request)
            return .json(200, self.tokenSuccessJSON)
        }

        let token = try await fetchToken(api, targetBaseURL: baseURL)

        XCTAssertEqual(token.value, "abc123")
        XCTAssertEqual(token.expiresIn, 3_600)
        let currentBaseURL = await api.currentBaseURL()
        XCTAssertEqual(currentBaseURL, baseURL)

        let request = try XCTUnwrap(log.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1.0/account/token")
        let appId = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: true)?
            .queryItems?
            .first(where: { $0.name == "appId" })?
            .value
        XCTAssertEqual(appId, "app-id")
    }

    func testListStationsSuccessReturnsStations() async throws {
        let log = RequestLog()
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, self.stationListSuccessJSON)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), [42])
        XCTAssertEqual(stations.first?.displayName, "Roof")
        let request = try XCTUnwrap(log.requests.first)
        XCTAssertEqual(request.url?.path, "/v1.0/station/list")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
    }

    func testFetchStationLatestSuccessReturnsTelemetry() async throws {
        let log = RequestLog()
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, self.stationLatestSuccessJSON)
        }

        let latest = try await api.fetchStationLatest(token: "token-1", stationId: 42)

        XCTAssertEqual(latest.generationPower, 1_200.5)
        XCTAssertEqual(latest.batterySOC, 76)
        XCTAssertEqual(latest.lastUpdateTime, 1_700_000_000)
        let request = try XCTUnwrap(log.requests.first)
        XCTAssertEqual(request.url?.path, "/v1.0/station/latest")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
    }

    func testFetchTokenSuccessFalseOn200StillThrowsInvalidCredentials() async throws {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":false,"code":"2102","msg":"invalid password"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .invalidCredentials(let message) = error else {
            return XCTFail("Expected invalidCredentials, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "invalid password")
    }

    // MARK: - 200 success:false message sanitization and token validation

    func testFetchTokenSuccessFalseWithHTMLMessageUsesSafeFallback() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":false,"code":"2102","msg":"<html><body><h1>Bad credentials</h1></body></html>"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .invalidCredentials(let message) = error else {
            return XCTFail("Expected invalidCredentials, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Kimlik bilgileri reddedildi (HTTP 200)")
        XCTAssertFalse(message.contains("<"))
        XCTAssertFalse(message.localizedLowercase.contains("html"))
        XCTAssertEqual(error.errorDescription, "Kimlik doğrulama hatası: Kimlik bilgileri reddedildi (HTTP 200)")
    }

    func testListStationsSuccessFalseWithLongMessageIsSanitizedAndCapped() async {
        let longMessage = String(repeating: "x", count: 260)
        let (api, _) = await makeAPI { _ in
            .json(
                200,
                #"{"success":false,"code":"500","msg":"Satır 1\n\tSatır 2 "#
                    + longMessage
                    + #""}"#
            )
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        let collapsed = "Satır 1 Satır 2 " + longMessage
        let expected = String(collapsed.prefix(200)) + "…"
        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, expected)
        XCTAssertEqual(message.count, 201)
        XCTAssertTrue(message.hasSuffix("…"))
        XCTAssertFalse(message.contains("\n"))
        XCTAssertFalse(message.contains("\t"))
    }

    func testStationLatestSuccessFalseWithNormalMessageThrowsServerError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":false,"code":"500","msg":"Anlık veri kaynağı yanıt vermedi"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Anlık veri kaynağı yanıt vermedi")
        XCTAssertEqual(error.errorDescription, "Deye Sunucu Hatası: Anlık veri kaynağı yanıt vermedi")
    }

    func testErrorStatusJSONWithHTMLMessageUsesFallback() async {
        let (api, _) = await makeAPI { _ in
            .json(400, #"{"success":false,"code":"400","msg":"<b>Bad request</b>"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .requestError(let statusCode, let message) = error else {
            return XCTFail("Expected requestError, got \(String(describing: error))")
        }
        XCTAssertEqual(statusCode, 400)
        XCTAssertEqual(message, "Sunucu isteği reddetti")
        XCTAssertFalse(message.contains("<"))
    }

    func testPlainTextSnippetCollapsesControlCharactersAndCapsLength() async {
        let longText = String(repeating: "a", count: 250)
        let (api, _) = await makeAPI { _ in
            .text(500, "First\n\tline\r\n" + longText)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        let collapsed = "First line " + longText
        let expected = String(collapsed.prefix(200)) + "…"
        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, expected)
        XCTAssertEqual(message.count, 201)
        XCTAssertFalse(message.contains("\n"))
        XCTAssertFalse(message.contains("\t"))
        XCTAssertFalse(message.contains("\r"))
    }

    func testFetchTokenSuccessWithMissingTokenThrowsDecodingError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":true,"code":"1000000","msg":"success","expiresIn":"3600"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .decodingError(let detail) = error else {
            return XCTFail("Expected decodingError, got \(String(describing: error))")
        }
        XCTAssertEqual(detail, "yanıtta erişim anahtarı eksik veya geçersiz")
        XCTAssertEqual(error.errorDescription, "Sunucu yanıtı okunamadı: yanıtta erişim anahtarı eksik veya geçersiz")
        XCTAssertFalse(error.localizedDescription.contains("HTTP 200"))
    }

    func testFetchTokenSuccessWithWhitespaceOnlyTokenThrowsDecodingError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":true,"accessToken":"   \n\t","expiresIn":"3600"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .decodingError(let detail) = error else {
            return XCTFail("Expected decodingError, got \(String(describing: error))")
        }
        XCTAssertEqual(detail, "yanıtta erişim anahtarı eksik veya geçersiz")
    }

    func testFetchTokenSuccessWithBearerOnlyTokenThrowsDecodingError() async {
        for rawToken in ["Bearer   ", "Bearer"] {
            let (api, _) = await makeAPI { _ in
                .json(200, #"{"success":true,"accessToken":"\#(rawToken)","expiresIn":"3600"}"#)
            }

            let error = await captureAPIError {
                _ = try await self.fetchToken(api)
            }

            guard let error, case .decodingError(let detail) = error else {
                return XCTFail("Expected decodingError for \(rawToken), got \(String(describing: error))")
            }
            XCTAssertEqual(detail, "yanıtta erişim anahtarı eksik veya geçersiz")
        }
    }

    func testUnexpectedNonErrorStatusMapsToInvalidResponse() async {
        let (api, _) = await makeAPI { _ in
            .empty(304)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .invalidResponse = error else {
            return XCTFail("Expected invalidResponse, got \(String(describing: error))")
        }
        XCTAssertEqual(error.errorDescription, "Sunucudan geçersiz veri alındı")
    }

    // MARK: - fetchToken HTTP errors

    func testFetchTokenBadRequestMapsToInvalidCredentialsWithServerMessage() async {
        let (api, _) = await makeAPI { _ in
            .json(400, #"{"success":false,"code":"2102","msg":"Geçersiz uygulama şifresi"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .invalidCredentials(let message) = error else {
            return XCTFail("Expected invalidCredentials, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Geçersiz uygulama şifresi")
        XCTAssertEqual(error.errorDescription, "Kimlik doğrulama hatası: Geçersiz uygulama şifresi")
    }

    func testFetchTokenForbiddenMapsToInvalidCredentialsWithServerMessage() async {
        let (api, _) = await makeAPI { _ in
            .json(403, #"{"success":false,"message":"Uygulama devre dışı"}"#)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .invalidCredentials(let message) = error else {
            return XCTFail("Expected invalidCredentials, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Uygulama devre dışı")
    }

    func testFetchTokenUnauthorizedWithEmptyBodyThrowsUnauthorized() async {
        let (api, _) = await makeAPI { _ in
            .empty(401)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .unauthorized = error else {
            return XCTFail("Expected unauthorized, got \(String(describing: error))")
        }
        XCTAssertEqual(error.errorDescription, "Oturum süresi doldu (401 Unauthorized)")
    }

    func testFetchTokenServerErrorWithHTMLBodyMapsToServerErrorWithoutHTML() async {
        let (api, _) = await makeAPI { _ in
            .html(500, self.htmlServerError)
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Sunucu geçici bir hata döndürdü (HTTP 500)")
        XCTAssertFalse(message.contains("<"))
        XCTAssertFalse(message.localizedLowercase.contains("html"))
        XCTAssertEqual(error.errorDescription, "Deye Sunucu Hatası: Sunucu geçici bir hata döndürdü (HTTP 500)")
    }

    func testFetchTokenMalformedJSONOn200ThrowsDecodingError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, "not-json")
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .decodingError(let detail) = error else {
            return XCTFail("Expected decodingError, got \(String(describing: error))")
        }
        XCTAssertEqual(detail, "geçersiz JSON yanıtı")
        XCTAssertEqual(error.errorDescription, "Sunucu yanıtı okunamadı: geçersiz JSON yanıtı")
        XCTAssertFalse(error.localizedDescription.contains("Ağ hatası"))
    }

    func testFetchTokenTimeoutThrowsNetworkError() async {
        let (api, _) = await makeAPI { _ in
            .failure(URLError(.timedOut))
        }

        let error = await captureAPIError {
            _ = try await self.fetchToken(api)
        }

        guard let error, case .networkError(let underlying) = error else {
            return XCTFail("Expected networkError, got \(String(describing: error))")
        }
        XCTAssertEqual((underlying as? URLError)?.code, .timedOut)
        XCTAssertTrue(error.errorDescription?.hasPrefix("Ağ hatası:") == true)
    }

    // MARK: - listStations HTTP errors

    func testListStationsBadRequestMapsToRequestErrorWithMessageField() async {
        let (api, _) = await makeAPI { _ in
            .json(400, #"{"success":false,"code":"400","message":"Geçersiz istek"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .requestError(let statusCode, let message) = error else {
            return XCTFail("Expected requestError, got \(String(describing: error))")
        }
        XCTAssertEqual(statusCode, 400)
        XCTAssertEqual(message, "Geçersiz istek")
        XCTAssertEqual(error.errorDescription, "İstek hatası (HTTP 400): Geçersiz istek")
    }

    func testListStationsForbiddenMapsToRequestErrorWithMessage() async {
        let (api, _) = await makeAPI { _ in
            .json(403, #"{"success":false,"msg":"Bu hesap için yetki yok"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .requestError(let statusCode, let message) = error else {
            return XCTFail("Expected requestError, got \(String(describing: error))")
        }
        XCTAssertEqual(statusCode, 403)
        XCTAssertEqual(message, "Bu hesap için yetki yok")
    }

    func testListStationsUnauthorizedWithJSONBodyThrowsUnauthorized() async {
        let (api, _) = await makeAPI { _ in
            .json(401, #"{"success":false,"code":"401","msg":"Token expired"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .unauthorized = error else {
            return XCTFail("Expected unauthorized, got \(String(describing: error))")
        }
    }

    func testListStationsServerErrorWithHTMLBodyMapsToServerErrorWithoutHTML() async {
        let (api, _) = await makeAPI { _ in
            .html(502, "<html><body><h1>502 Bad Gateway</h1></body></html>")
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Sunucu geçici bir hata döndürdü (HTTP 502)")
        XCTAssertFalse(message.contains("<"))
        XCTAssertFalse(message.localizedLowercase.contains("html"))
    }

    func testListStationsServerErrorWithPlainTextSnippetKeepsReadableMessage() async {
        let (api, _) = await makeAPI { _ in
            .text(503, "Service temporarily unavailable")
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Service temporarily unavailable")
    }

    func testListStationsMalformedJSONOn200ThrowsDecodingError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":true,"stationList":["#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .decodingError(let detail) = error else {
            return XCTFail("Expected decodingError, got \(String(describing: error))")
        }
        XCTAssertEqual(detail, "geçersiz JSON yanıtı")
        XCTAssertEqual(error.errorDescription, "Sunucu yanıtı okunamadı: geçersiz JSON yanıtı")
    }

    func testListStationsTransportFailureThrowsNetworkError() async {
        let (api, _) = await makeAPI { _ in
            .failure(URLError(.notConnectedToInternet))
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .networkError(let underlying) = error else {
            return XCTFail("Expected networkError, got \(String(describing: error))")
        }
        XCTAssertEqual((underlying as? URLError)?.code, .notConnectedToInternet)
        XCTAssertTrue(error.errorDescription?.hasPrefix("Ağ hatası:") == true)
    }

    // MARK: - fetchStationLatest HTTP errors

    func testStationLatestBadRequestWithoutServerMessageUsesFallbackMessage() async {
        let (api, _) = await makeAPI { _ in
            .json(400, #"{"success":false,"code":"400"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .requestError(let statusCode, let message) = error else {
            return XCTFail("Expected requestError, got \(String(describing: error))")
        }
        XCTAssertEqual(statusCode, 400)
        XCTAssertEqual(message, "Sunucu isteği reddetti")
        XCTAssertEqual(error.errorDescription, "İstek hatası (HTTP 400): Sunucu isteği reddetti")
    }

    func testStationLatestForbiddenWithoutServerMessageUsesFallbackMessage() async {
        let (api, _) = await makeAPI { _ in
            .empty(403)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .requestError(let statusCode, let message) = error else {
            return XCTFail("Expected requestError, got \(String(describing: error))")
        }
        XCTAssertEqual(statusCode, 403)
        XCTAssertEqual(message, "Bu işlem için yetkiniz yok")
        XCTAssertEqual(error.errorDescription, "İstek hatası (HTTP 403): Bu işlem için yetkiniz yok")
    }

    func testStationLatestUnauthorizedWithJSONBodyThrowsUnauthorized() async {
        let (api, _) = await makeAPI { _ in
            .json(401, #"{"success":false,"code":"401","msg":"Unauthorized"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .unauthorized = error else {
            return XCTFail("Expected unauthorized, got \(String(describing: error))")
        }
    }

    func testStationLatestServerErrorWithJSONMessageMapsToServerError() async {
        let (api, _) = await makeAPI { _ in
            .json(500, #"{"success":false,"code":"500","msg":"Veritabanı hatası"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Veritabanı hatası")
        XCTAssertEqual(error.errorDescription, "Deye Sunucu Hatası: Veritabanı hatası")
    }

    func testStationLatestServerErrorWithEmptyBodyMapsToServerErrorWithHTTPStatus() async {
        let (api, _) = await makeAPI { _ in
            .empty(500)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Sunucu geçici bir hata döndürdü (HTTP 500)")
    }

    func testStationLatestSchemaMismatchOn200ThrowsDecodingError() async {
        let (api, _) = await makeAPI { _ in
            .json(200, #"{"success":true,"generationPower":"not-a-number"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.fetchStationLatest(token: "token-1", stationId: 42)
        }

        guard let error, case .decodingError(let detail) = error else {
            return XCTFail("Expected decodingError, got \(String(describing: error))")
        }
        XCTAssertEqual(detail, "alan türü beklenenden farklı: generationPower")
        XCTAssertFalse(error.localizedDescription.contains("Ağ hatası"))
    }

    // MARK: - Cross-cutting guarantees

    func testErrorStatusWithSuccessShapedJSONBodyIsRejectedBeforeDecoding() async {
        let (tokenAPI, _) = await makeAPI { _ in
            .json(500, self.tokenSuccessJSON)
        }
        let tokenError = await captureAPIError {
            _ = try await self.fetchToken(tokenAPI)
        }
        guard let tokenError, case .serverError(let tokenMessage) = tokenError else {
            return XCTFail("Expected serverError, got \(String(describing: tokenError))")
        }
        XCTAssertEqual(tokenMessage, "Sunucu geçici bir hata döndürdü (HTTP 500)")

        let (listAPI, _) = await makeAPI { _ in
            .json(400, self.stationListSuccessJSON)
        }
        let listError = await captureAPIError {
            _ = try await listAPI.listStations(token: "token-1")
        }
        guard let listError, case .requestError(let statusCode, let message) = listError else {
            return XCTFail("Expected requestError, got \(String(describing: listError))")
        }
        XCTAssertEqual(statusCode, 400)
        XCTAssertEqual(message, "Sunucu isteği reddetti")

        let (latestAPI, _) = await makeAPI { _ in
            .json(503, self.stationLatestSuccessJSON)
        }
        let latestError = await captureAPIError {
            _ = try await latestAPI.fetchStationLatest(token: "token-1", stationId: 42)
        }
        guard let latestError, case .serverError(let latestMessage) = latestError else {
            return XCTFail("Expected serverError, got \(String(describing: latestError))")
        }
        XCTAssertEqual(latestMessage, "Sunucu geçici bir hata döndürdü (HTTP 503)")
    }

    func testErrorDescriptionsAreDistinctAndUserFacing() {
        let errors: [DeyeAPIError] = [
            .invalidCredentials("x"),
            .unauthorized,
            .serverError("x"),
            .requestError(statusCode: 400, message: "x"),
            .invalidResponse,
            .decodingError("x"),
            .networkError(URLError(.timedOut))
        ]
        let descriptions = errors.compactMap(\.errorDescription)

        XCTAssertEqual(descriptions.count, errors.count)
        XCTAssertEqual(Set(descriptions).count, errors.count)
        XCTAssertTrue(descriptions[0].contains("Kimlik doğrulama hatası"))
        XCTAssertTrue(descriptions[1].contains("401"))
        XCTAssertTrue(descriptions[2].contains("Deye Sunucu Hatası"))
        XCTAssertTrue(descriptions[3].contains("İstek hatası (HTTP 400)"))
        XCTAssertTrue(descriptions[4].contains("geçersiz veri"))
        XCTAssertTrue(descriptions[5].contains("Sunucu yanıtı okunamadı"))
        XCTAssertTrue(descriptions[6].contains("Ağ hatası"))
    }
}
