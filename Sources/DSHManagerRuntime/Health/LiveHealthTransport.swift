import CFNetwork
import DSHManagerCore
import Foundation

public final class LiveHealthRequestPerformer: HealthRequestPerforming, @unchecked Sendable {
    private let session: URLSession

    public init(timeout: TimeInterval = 2) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
            kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0
        ]
        session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    public func perform(_ request: URLRequest) async throws -> HealthHTTPResponse {
        let (data, response) = try await session.data(for: request)
        _ = data
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            guard let key = key as? String, let value = value as? String else { continue }
            if let existingKey = headers.keys.first(where: { $0.lowercased() == key.lowercased() }) {
                headers[existingKey] = headers[existingKey]! + ", " + value
            } else {
                headers[key] = value
            }
        }
        return HealthHTTPResponse(statusCode: http.statusCode, headers: headers, url: http.url)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct LiveAPIHealthProbe: APIHealthProbing {
    let transport: any HealthRequestPerforming

    func probe(ready: ReadyURL) async -> APICapability {
        var components = URLComponents(url: ready.cleanURL, resolvingAgainstBaseURL: false)
        components?.path = "/connect"
        components?.queryItems = [URLQueryItem(name: "token", value: ready.startupToken),
                                  URLQueryItem(name: "interactions", value: "none")]
        guard let url = components?.url else { return .unavailable(reason: "api_url_invalid") }
        var request = URLRequest(url: url,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 2)
        request.httpMethod = "GET"
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        do {
            let response = try await transport.perform(request)
            guard response.statusCode == 302,
                  HealthProbe.hasValidSignedCookie(response.header("Set-Cookie")) else {
                return .unavailable(reason: "api_handshake_failed")
            }
            return .available
        } catch {
            return .unavailable(reason: "api_handshake_failed")
        }
    }
}
