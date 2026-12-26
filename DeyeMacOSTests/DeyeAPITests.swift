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

    // MARK: - listStations pagination

    func testListStationsFullFirstPageReachingTotalMakesSingleRequest() async throws {
        let log = RequestLog()
        let body = stationListBody(stationItems(Array(1...50)), total: 50)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...50).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 1)
        let request = try XCTUnwrap(log.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1.0/station/list")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
        let paging = try requestedPaging(request)
        XCTAssertEqual(paging.page, 1)
        XCTAssertEqual(paging.size, 50)
    }

    func testListStationsFetchesAllPagesUntilTotalReached() async throws {
        let log = RequestLog()
        let pages: [Int: String] = [
            1: stationListBody(stationItems(Array(1...50)), total: 130),
            2: stationListBody(stationItems(Array(51...100)), total: 130),
            3: stationListBody(stationItems(Array(101...130)), total: 130)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":130,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...130).map { Int64($0) })
        XCTAssertEqual(stations.first?.displayName, "Station 1")
        XCTAssertEqual(stations.last?.displayName, "Station 130")

        let requests = log.requests
        XCTAssertEqual(requests.count, 3)
        let paging = try requests.map { try requestedPaging($0) }
        XCTAssertEqual(paging.map(\.page), [1, 2, 3])
        XCTAssertEqual(paging.map(\.size), [50, 50, 50])
        for request in requests {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1.0/station/list")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        }
    }

    func testListStationsDeduplicatesIdsAcrossPagesPreservingFirstOccurrence() async throws {
        let log = RequestLog()
        let pages: [Int: String] = [
            1: stationListBody(stationItems(Array(1...50)), total: 100),
            2: stationListBody(stationItems(Array(31...80), namePrefix: "Duplicate"), total: 100),
            3: stationListBody(stationItems(Array(81...100)), total: 100)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":100,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...100).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 3)
        XCTAssertEqual(try log.requests.map { try requestedPaging($0).page }, [1, 2, 3])
        XCTAssertEqual(stations.first(where: { $0.resolvedId == 31 })?.displayName, "Station 31")
        XCTAssertEqual(stations.first(where: { $0.resolvedId == 80 })?.displayName, "Duplicate 80")
        XCTAssertEqual(stations.first(where: { $0.resolvedId == 100 })?.displayName, "Station 100")
    }

    func testListStationsCrossPageOverlapContinuesUntilUniqueTotalReached() async throws {
        let log = RequestLog()
        // 100 stations; page 2 overlaps page 1 by 10 stations (41-50) after the list shifted.
        // Raw item count reaches 100 on page 2, but only 90 unique stations exist so far,
        // so page 3 (91-100) must still be fetched.
        let pages: [Int: String] = [
            1: stationListBody(stationItems(Array(1...50)), total: 100),
            2: stationListBody(stationItems(Array(41...90), namePrefix: "Overlap"), total: 100),
            3: stationListBody(stationItems(Array(91...100)), total: 100)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":100,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...100).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 3)
        XCTAssertEqual(try log.requests.map { try requestedPaging($0).page }, [1, 2, 3])
        XCTAssertEqual(stations.first(where: { $0.resolvedId == 41 })?.displayName, "Station 41")
        XCTAssertEqual(stations.first(where: { $0.resolvedId == 100 })?.displayName, "Station 100")
    }

    func testListStationsKeptItemsWithoutResolvedIdCountTowardTotal() async throws {
        let log = RequestLog()
        // 100 stations: each page has 48 identified stations plus 2 without a resolved id.
        // Items without an id cannot be deduplicated and are all kept, so they count toward
        // the total; without them only 96 unique stations would be counted and page 3 would
        // be requested needlessly.
        let page1 = stationItems(Array(1...48)) + [
            #"{"name":"Unidentified A"}"#,
            #"{"name":"Unidentified B"}"#
        ]
        let page2 = stationItems(Array(51...98)) + [
            #"{"name":"Unidentified C"}"#,
            #"{"name":"Unidentified D"}"#
        ]
        let pages: [Int: String] = [
            1: stationListBody(page1, total: 100),
            2: stationListBody(page2, total: 100)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":100,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(log.requests.count, 2)
        XCTAssertEqual(stations.count, 100)
        XCTAssertEqual(
            stations.map(\.resolvedId),
            Array(1...48).map { Int64($0) } + [nil, nil]
                + Array(51...98).map { Int64($0) } + [nil, nil]
        )
        XCTAssertEqual(
            stations.suffix(3).map(\.displayName),
            ["Station 98", "Unidentified C", "Unidentified D"]
        )
    }

    func testListStationsCrossPageOverlapStillStopsOnShortPage() async throws {
        let log = RequestLog()
        // Raw count and unique count both stay below total 100, but page 2 is short (20 items):
        // a short page still means the server has no more items, so paging stops there.
        let pages: [Int: String] = [
            1: stationListBody(stationItems(Array(1...50)), total: 100),
            2: stationListBody(stationItems(Array(31...50), namePrefix: "Overlap"), total: 100)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":100,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...50).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 2)
    }

    func testListStationsDeduplicatesByResolvedIdAndKeepsItemsWithoutResolvedId() async throws {
        let log = RequestLog()
        let items = [
            #"{"stationId":7,"name":"First"}"#,
            #"{"id":7,"name":"Same resolved id"}"#,
            #"{"stationId":8,"id":9,"name":"Station id wins"}"#,
            #"{"id":8,"name":"Duplicate of stationId 8"}"#,
            #"{"name":"No identifier"}"#,
            #"{"name":"No identifier"}"#
        ]
        let body = stationListBody(items, total: items.count)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(log.requests.count, 1)
        XCTAssertEqual(stations.map(\.resolvedId), [7, 8, nil, nil])
        XCTAssertEqual(stations.map(\.displayName), ["First", "Station id wins", "No identifier", "No identifier"])
    }

    func testListStationsTotalLargerThanAvailablePagesStopsOnShortPage() async throws {
        let log = RequestLog()
        let pages: [Int: String] = [
            1: stationListBody(stationItems(Array(1...50)), total: 150),
            2: stationListBody(stationItems(Array(51...60)), total: 150)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            return .json(200, pages[page] ?? #"{"success":true,"total":150,"stationList":[]}"#)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...60).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 2)
    }

    func testListStationsTotalLargerThanAvailablePagesStopsOnEmptyPage() async throws {
        let log = RequestLog()
        let bodies: [String] = [
            stationListBody(stationItems(Array(1...50)), total: 200),
            stationListBody(stationItems(Array(51...100)), total: 200),
            stationListBody([], total: 200)
        ]
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            let body = bodies.indices.contains(page - 1) ? bodies[page - 1] : bodies[2]
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...100).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 3)
        XCTAssertEqual(try log.requests.map { try requestedPaging($0).page }, [1, 2, 3])
    }

    func testListStationsShortFirstPageStopsAfterOneRequest() async throws {
        let log = RequestLog()
        let body = stationListBody(stationItems(Array(1...20)), total: 120)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...20).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 1)
    }

    func testListStationsTotalSmallerThanReturnedItemsKeepsAllItemsAndStops() async throws {
        let log = RequestLog()
        let body = stationListBody(stationItems(Array(1...50)), total: 10)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...50).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 1)
    }

    func testListStationsMissingTotalTreatsFullFirstPageAsWholeList() async throws {
        let log = RequestLog()
        let body = stationListBody(stationItems(Array(1...50)), total: nil)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(stations.map(\.resolvedId), Array(1...50).map { Int64($0) })
        XCTAssertEqual(log.requests.count, 1)
    }

    func testListStationsStopsAtPageCapWhenTotalNeverReached() async throws {
        let log = RequestLog()
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? 1
            let start = (page - 1) * 50 + 1
            let body = self.stationListBody(self.stationItems(Array(start...(start + 49))), total: 100_000)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(log.requests.count, 20)
        XCTAssertEqual(stations.count, 1_000)
        XCTAssertEqual(stations.map(\.resolvedId), Array(1...1000).map { Int64($0) })
        XCTAssertEqual(try log.requests.last.map { try requestedPaging($0).page }, 20)
    }

    func testListStationsStopsAtPageCapWhenServerRepeatsSamePage() async throws {
        let log = RequestLog()
        let body = stationListBody(stationItems(Array(1...50)), total: 100_000)
        let (api, _) = await makeAPI { request in
            log.record(request)
            return .json(200, body)
        }

        let stations = try await api.listStations(token: "token-1")

        XCTAssertEqual(log.requests.count, 20)
        XCTAssertEqual(stations.map(\.resolvedId), Array(1...50).map { Int64($0) })
    }

    func testListStationsUnauthorizedOnLaterPagePropagatesUnauthorized() async throws {
        let log = RequestLog()
        let firstPage = stationListBody(stationItems(Array(1...50)), total: 100)
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            if page == 1 {
                return .json(200, firstPage)
            }
            return .json(401, #"{"success":false,"code":"401","msg":"Token expired"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .unauthorized = error else {
            return XCTFail("Expected unauthorized, got \(String(describing: error))")
        }
        XCTAssertEqual(log.requests.count, 2)
    }

    func testListStationsServerErrorOnLaterPagePropagatesError() async throws {
        let log = RequestLog()
        let firstPage = stationListBody(stationItems(Array(1...50)), total: 100)
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            if page == 1 {
                return .json(200, firstPage)
            }
            return .json(503, #"{"success":false,"code":"503","msg":"Sayfa geçici olarak kullanılamıyor"}"#)
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Sayfa geçici olarak kullanılamıyor")
        XCTAssertEqual(log.requests.count, 2)
    }

    func testListStationsSuccessFalseOnLaterPagePropagatesServerError() async throws {
        let log = RequestLog()
        let firstPage = stationListBody(stationItems(Array(1...50)), total: 100)
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            if page == 1 {
                return .json(200, firstPage)
            }
            return .json(
                200,
                #"{"success":false,"code":"500","msg":"İkinci sayfa okunamadı","total":100,"stationList":[]}"#
            )
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .serverError(let message) = error else {
            return XCTFail("Expected serverError, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "İkinci sayfa okunamadı")
        XCTAssertEqual(log.requests.count, 2)
    }

    func testListStationsNetworkFailureOnLaterPagePropagatesNetworkError() async throws {
        let log = RequestLog()
        let firstPage = stationListBody(stationItems(Array(1...50)), total: 100)
        let (api, _) = await makeAPI { request in
            log.record(request)
            let page = self.stationRequestPage(request) ?? -1
            if page == 1 {
                return .json(200, firstPage)
            }
            return .failure(URLError(.networkConnectionLost))
        }

        let error = await captureAPIError {
            _ = try await api.listStations(token: "token-1")
        }

        guard let error, case .networkError(let underlying) = error else {
            return XCTFail("Expected networkError, got \(String(describing: error))")
        }
        XCTAssertEqual((underlying as? URLError)?.code, .networkConnectionLost)
        XCTAssertEqual(log.requests.count, 2)
    }

    // MARK: - Pagination test helpers

    private func stationListBody(_ itemsJSON: [String], total: Int?) -> String {
        let totalField = total.map { #","total":\#($0)"# } ?? ""
        return #"{"success":true,"code":"1000000","msg":"success"\#(totalField),"stationList":[\#(itemsJSON.joined(separator: ","))]}"#
    }

    private func stationItemJSON(id: Int, name: String? = nil) -> String {
        if let name {
            return #"{"stationId":\#(id),"name":"\#(name)"}"#
        }
        return #"{"stationId":\#(id)}"#
    }

    private func stationItems(_ ids: [Int], namePrefix: String = "Station") -> [String] {
        ids.map { stationItemJSON(id: $0, name: "\(namePrefix) \($0)") }
    }

    /// Reads the request body from either `httpBody` or the stream URLSession hands to `URLProtocol`.
    private func requestBodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 {
                break
            }
            data.append(buffer, count: read)
        }
        return data
    }

    private func stationRequestPage(_ request: URLRequest) -> Int? {
        guard let data = requestBodyData(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let page = object["page"] as? Int else {
            return nil
        }
        return page
    }

    private func requestedPaging(
        _ request: URLRequest,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (page: Int, size: Int) {
        let data = try XCTUnwrap(requestBodyData(request), "Missing station/list request body", file: file, line: line)
        let paging = try JSONDecoder().decode(StationListRequest.self, from: data)
        return (paging.page, paging.size)
    }

    // MARK: - Data center validation

    func testSetDataCenterAcceptsValidCustomEndpointAndNormalizesBaseURL() async throws {
        let api = DeyeAPI(configuration: .ephemeral)
        let initial = await api.currentBaseURL()
        XCTAssertEqual(initial, URL(string: "https://eu1-developer.deyecloud.com/v1.0/"))

        let custom = DeyeDataCenter(
            id: "custom",
            name: "Özel",
            apiURL: "HTTPS://API.Example.com/v1.0",
            isCustom: true
        )
        try await api.setDataCenter(custom)

        let current = await api.currentBaseURL()
        XCTAssertEqual(current, URL(string: "https://api.example.com/v1.0/"))
    }

    func testSetDataCenterRejectsInvalidEndpointAndKeepsPreviousBaseURL() async throws {
        let api = DeyeAPI(configuration: .ephemeral)
        let valid = DeyeDataCenter(
            id: "custom",
            name: "Özel",
            apiURL: "https://api.example.com/v1.0/",
            isCustom: true
        )
        try await api.setDataCenter(valid)
        let validURL = URL(string: "https://api.example.com/v1.0/")!
        let before = await api.currentBaseURL()
        XCTAssertEqual(before, validURL)

        let invalidCases: [(DeyeDataCenter, DeyeDataCenterValidationError)] = [
            (DeyeDataCenter(id: "custom", name: "HTTP", apiURL: "http://api.example.com/v1.0/", isCustom: true), .unsupportedScheme),
            (DeyeDataCenter(id: "custom", name: "No path", apiURL: "https://api.example.com", isCustom: true), .invalidPath),
            (DeyeDataCenter(id: "custom", name: "Placeholder", apiURL: "https://", isCustom: true), .missingHost)
        ]

        for (center, expectedError) in invalidCases {
            do {
                try await api.setDataCenter(center)
                XCTFail("Expected \(expectedError) for \(center.apiURL)")
            } catch {
                XCTAssertEqual(error as? DeyeDataCenterValidationError, expectedError)
            }
            let current = await api.currentBaseURL()
            XCTAssertEqual(current, validURL)
        }
    }
}
