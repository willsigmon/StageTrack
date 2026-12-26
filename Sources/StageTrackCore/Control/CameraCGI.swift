import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum CGICommand: Equatable, Sendable {
    case recall(Int), store(Int), home, stop, stopZoom, deviceInfo

    public func url(host: String, port: Int = 80, maxPreset: Int = 89) throws -> URL {
        guard CameraConfiguration.validHost(host), (1...65535).contains(port) else {
            throw CameraError.invalidAddress
        }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host.contains(":") ? "[\(host)]" : host
        parts.port = port == 80 ? nil : port
        parts.path = "/cgi-bin/ptzctrl.cgi"
        switch self {
        case .recall(let id), .store(let id):
            let limit = min(254, max(0, maxPreset))
            guard (0...limit).contains(id) else { throw CameraError.invalidPreset(limit: limit) }
            let action = self == .recall(id) ? "poscall" : "posset"
            parts.query = "ptzcmd&\(action)&\(id)"
        case .home:
            parts.query = "ptzcmd&home"
        case .stop:
            parts.query = "ptzcmd&ptzstop&1&1"
        case .stopZoom:
            parts.query = "ptzcmd&zoomstop&1"
        case .deviceInfo:
            parts.path = "/cgi-bin/param.cgi"
            parts.query = "get_device_conf"
        }
        guard let url = parts.url else { throw CameraError.invalidAddress }
        return url
    }
}

/// The operator explicitly chooses CGI for home and presets. Never replay a
/// possibly successful VISCA command on another transport after a timeout.
public struct CameraCGI: Sendable {
    let host: String
    let port: Int
    let maxPreset: Int
    private let session: URLSession

    private static let cameraSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config)
    }()

    public init(host: String, port: Int = 80, maxPreset: Int = 89, session: URLSession? = nil) {
        self.host = host
        self.port = port
        self.maxPreset = maxPreset
        self.session = session ?? Self.cameraSession
    }

    @discardableResult
    public func perform(_ command: CGICommand) async throws -> Data {
        let url = try command.url(host: host, port: port, maxPreset: maxPreset)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw CameraError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else { throw CameraError.http(http.statusCode) }
        if let status = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["status"] as? Int,
           !(200..<300).contains(status) {
            throw CameraError.http(status)
        }
        return data
    }

    public func stopMotion() async throws {
        // Await both attempts even if one fails. Leaving an async-let scope
        // on the first thrown error would cancel the other stop.
        async let panTilt = stopResult(.stop)
        async let zoom = stopResult(.stopZoom)
        let results = await (panTilt, zoom)
        try results.0.get()
        try results.1.get()
    }

    private func stopResult(_ command: CGICommand) async -> Result<Void, Error> {
        do {
            try await perform(command)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    public func deviceInfo() async throws -> String {
        let data = try await perform(.deviceInfo)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let details = json["data"] as? [String: Any] else { throw CameraError.malformedResponse }
        let fields = ["devname", "device_model", "versioninfo"].compactMap { details[$0] as? String }
        guard !fields.isEmpty else { throw CameraError.malformedResponse }
        return fields.joined(separator: " · ")
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
